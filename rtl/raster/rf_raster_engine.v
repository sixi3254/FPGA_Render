`timescale 1ns/1ps
`include "rf_defs.vh"

// Scalable N-Strip Parallel Framebuffer-Free Scanline Rasterization Engine.
// Supports NUM_STRIPS = 1, 2, 4, or 8 (any divisor of RENDER_WIDTH) to adapt
// cleanly across Xilinx 7-Series devices from Artix-7 15T/35T up to 200T/Kintex-7.
//
// Features:
//   - Shared 6-stage rf_triangle_setup broadcasting records to N strips in VBlank.
//   - N independent rf_raster_strip + double-buffered Z-tested rf_line_buffer units.
//   - Optional auxiliary fragment pass (ENABLE_AUX_PASS=1) for procedural sprites
//     (e.g., spherical balls, particles, decals) sharing the exact same Z-buffer.
//   - Live performance telemetry: last_max_line_cycles, frame_tri_count, overflow flags.
module rf_raster_engine #(
    parameter integer RENDER_WIDTH       = 640,
    parameter integer RENDER_HEIGHT      = 480,
    parameter integer NUM_STRIPS         = 4,
    parameter integer TRI_CAPACITY       = 512,
    parameter integer COLOR_WIDTH        = `RF_COLOR_RGB444,
    parameter integer DEPTH_MODE         = `RF_DEPTH_LESS,
    parameter [COLOR_WIDTH-1:0] BACKGROUND_COLOR = {COLOR_WIDTH{1'b0}},
    parameter integer ENABLE_AUX_PASS    = 0
) (
    input  wire clk,
    input  wire rst,

    // Frame & scanline synchronization from video/bridge timing
    input  wire       frame_tick,
    input  wire       frame_boundary,
    input  wire       line_tick,
    input  wire [9:0] pixel_x,
    input  wire [9:0] pixel_y,
    input  wire       video_active,

    // Standard Projected Triangle Sink
    `RF_TRI_SINK_PORTS,

    // Optional Auxiliary Z-Buffered Fragment Injector (used when ENABLE_AUX_PASS=1)
    output wire                              aux_line_start,
    output wire [9:0]                        aux_render_y,
    output wire                              aux_cancel,
    input  wire                              aux_request_ready,
    input  wire                              aux_frag_valid,
    output wire                              aux_frag_ready,
    input  wire [9:0]                        aux_frag_x, aux_frag_y,
    input  wire signed [`RF_COORD_WIDTH-1:0] aux_frag_depth,
    input  wire [COLOR_WIDTH-1:0]            aux_frag_color,
    input  wire                              aux_line_done,

    // Pixel output & status
    output reg  [COLOR_WIDTH-1:0] scene_color,
    output reg                    scene_ready,
    output wire                   frame_published,
    output reg                    frame_draw,
    output wire                   next_line_ready,
    output wire                   line_overflow,
    output reg                    cache_overflow,

    // Performance profiling telemetry
    output reg  [15:0]            last_max_line_cycles,
    output reg  [$clog2(TRI_CAPACITY):0] frame_tri_count
);
    localparam integer STRIP_WIDTH = RENDER_WIDTH / NUM_STRIPS;
    localparam integer TRI_ADDR_W  = $clog2(TRI_CAPACITY);
    localparam A = `RF_AREA_WIDTH;
    localparam S = `RF_EDGE_STEP_WIDTH;
    localparam P = `RF_SETUP_RECORD_W;

    assign tri_ready = !rst;

    // Shared 6-stage triangle setup
    wire sv, svis;
    wire [9:0] min_x, max_x, min_y, max_y;
    wire [3*A-1:0] origins;
    wire [3*S-1:0] sx, sy;
    wire [2:0] inclusive;
    wire [A-1:0] area;
    wire [3*`RF_COORD_WIDTH-1:0] anchor;
    wire signed [A-1:0] dx, dy;
    wire [`RF_MAT_WIDTH-1:0]  material;
    wire [`RF_ATTR_WIDTH-1:0] attr;

    rf_triangle_setup #(
        .RENDER_WIDTH(RENDER_WIDTH),
        .RENDER_HEIGHT(RENDER_HEIGHT)
    ) u_setup (
        .clk(clk), .rst(rst || frame_tick),
        .tri_valid(tri_valid && tri_ready),
        .tri_x0(tri_x0), .tri_y0(tri_y0), .tri_z0(tri_z0),
        .tri_x1(tri_x1), .tri_y1(tri_y1), .tri_z1(tri_z1),
        .tri_x2(tri_x2), .tri_y2(tri_y2), .tri_z2(tri_z2),
        .tri_material(tri_material), .tri_attr(tri_attr),
        .setup_valid(sv), .setup_visible(svis),
        .min_x(min_x), .max_x(max_x), .min_y(min_y), .max_y(max_y),
        .setup_material(material), .setup_attr(attr),
        .edge_origin(origins), .edge_step_x(sx), .edge_step_y(sy),
        .edge_inclusive(inclusive),
        .area(area), .depth_anchor(anchor), .depth_dx(dx), .depth_dy(dy)
    );

    wire [P-1:0] prepared = {min_x, max_x, min_y, max_y, origins, sx, sy, inclusive,
                             area, anchor, dx, dy, material, attr};

    reg [TRI_ADDR_W:0] tri_count;
    wire accept_tri  = sv && svis;
    wire cache_write = accept_tri && (tri_count < TRI_CAPACITY);

    reg [7:0] done_pipe;
    reg launch;

    always @(posedge clk) begin
        launch <= 1'b0;
        if (rst || frame_tick) begin
            tri_count      <= 0;
            cache_overflow <= 1'b0;
            scene_ready    <= 1'b0;
            done_pipe      <= 8'd0;
        end else begin
            done_pipe <= {done_pipe[6:0], tri_frame_done};
            if (accept_tri) begin
                if (tri_count < TRI_CAPACITY)
                    tri_count <= tri_count + 1'b1;
                else
                    cache_overflow <= 1'b1;
            end
            if (done_pipe[7] && !scene_ready && !cache_overflow) begin
                scene_ready     <= 1'b1;
                frame_tri_count <= tri_count;
                launch          <= 1'b1;
            end
        end
    end

    wire [NUM_STRIPS-1:0] strips_done, cache_ready, line_ready, strip_overflow, frag_ready;

    assign frame_published = frame_boundary && scene_ready && (&line_ready);
    assign next_line_ready = !frame_draw || (pixel_y >= RENDER_HEIGHT - 1) || (&line_ready);

    always @(posedge clk) begin
        if (rst)
            frame_draw <= 1'b0;
        else if (frame_boundary)
            frame_draw <= frame_published;
    end

    wire advance_line = frame_draw && line_tick && (pixel_y < RENDER_HEIGHT - 1);
    wire publish      = frame_published || advance_line;
    wire [9:0] pub_y  = frame_published ? 10'd0 : (pixel_y + 10'd1);
    wire [9:0] disp_y = publish ? pub_y : pixel_y;
    wire cancel       = rst || frame_tick || publish || frame_boundary;

    localparam [2:0]
        S_WAIT      = 3'd0,
        S_START     = 3'd1,
        S_STRIPS    = 3'd2,
        S_AUX_START = 3'd3,
        S_AUX_RUN   = 3'd4,
        S_FINISH    = 3'd5;

    reg [2:0]  state;
    reg [9:0]  render_y;
    reg [15:0] line_cycles, max_cycles_cur;

    wire start_line  = (state == S_START) && (&cache_ready);
    wire finish_line = (state == S_FINISH);
    wire aux_sel     = ENABLE_AUX_PASS && ((state == S_AUX_START) || (state == S_AUX_RUN));

    assign aux_line_start = ENABLE_AUX_PASS && (state == S_AUX_START);
    assign aux_render_y   = render_y;
    assign aux_cancel     = cancel;
    assign aux_frag_ready = (&frag_ready) && aux_sel;

    always @(posedge clk) begin
        if (rst) begin
            state                <= S_WAIT;
            render_y             <= 10'd0;
            line_cycles          <= 16'd0;
            max_cycles_cur       <= 16'd0;
            last_max_line_cycles <= 16'd0;
        end else if (frame_tick) begin
            state                <= S_WAIT;
            last_max_line_cycles <= max_cycles_cur;
            max_cycles_cur       <= 16'd0;
        end else if (launch) begin
            render_y <= 10'd0;
            state    <= S_START;
        end else if (publish) begin
            render_y <= pub_y + 10'd1;
            state    <= (pub_y == RENDER_HEIGHT - 1) ? S_WAIT : S_START;
        end else if (frame_boundary) begin
            state <= S_WAIT;
        end else begin
            case (state)
                S_WAIT: begin end
                S_START: if (start_line) begin
                    state       <= S_STRIPS;
                    line_cycles <= 16'd0;
                end
                S_STRIPS: if ((&strips_done) && (&frag_ready)) begin
                    state <= ENABLE_AUX_PASS ? S_AUX_START : S_FINISH;
                end
                S_AUX_START: if (aux_request_ready) state <= S_AUX_RUN;
                S_AUX_RUN:   if (aux_line_done)     state <= S_FINISH;
                S_FINISH: begin
                    state <= S_WAIT;
                    if (line_cycles > max_cycles_cur)
                        max_cycles_cur <= line_cycles;
                end
                default: state <= S_WAIT;
            endcase
        end
        if (!rst && state != S_WAIT && state != S_START)
            line_cycles <= line_cycles + 16'd1;
    end

    assign line_overflow = (|strip_overflow) || cache_overflow;

    wire [COLOR_WIDTH-1:0] strip_color [0:NUM_STRIPS-1];

    genvar g;
    generate
        for (g = 0; g < NUM_STRIPS; g = g + 1) begin : g_strip
            localparam integer SX0 = g * STRIP_WIDTH;
            localparam integer SX1 = (g + 1) * STRIP_WIDTH;

            wire fv;
            wire [9:0] fx, fy;
            wire signed [`RF_COORD_WIDTH-1:0] fz;
            wire [COLOR_WIDTH-1:0] fcol;

            wire aux_hit = (aux_frag_x >= SX0) && (aux_frag_x < SX1);
            wire [9:0] local_fx = (aux_sel ? aux_frag_x : fx) - SX0[9:0];
            wire [9:0] local_rx = pixel_x - SX0[9:0];
            wire read_this_strip = video_active && (pixel_x >= SX0) && (pixel_x < SX1);

            rf_raster_strip #(
                .X0(SX0),
                .STRIP_WIDTH(STRIP_WIDTH),
                .RENDER_WIDTH(RENDER_WIDTH),
                .RENDER_HEIGHT(RENDER_HEIGHT),
                .TRI_CAPACITY(TRI_CAPACITY),
                .COLOR_WIDTH(COLOR_WIDTH),
                .USE_EXT_SHADER(0)
            ) u_strip (
                .clk(clk), .rst(rst), .cancel(cancel),
                .start(start_line), .row(render_y),
                .cache_write(cache_write),
                .cache_index(tri_count[TRI_ADDR_W-1:0]),
                .cache_payload(prepared),
                .triangle_count(tri_count),
                .ext_frag_valid(), .ext_frag_ready(1'b1),
                .ext_frag_x(), .ext_frag_y(), .ext_frag_depth(),
                .ext_frag_material(), .ext_frag_attr(),
                .ext_shade_valid(1'b0), .ext_shade_ready(),
                .ext_shade_x(10'd0), .ext_shade_y(10'd0),
                .ext_shade_depth(20'sd0), .ext_shade_color({COLOR_WIDTH{1'b0}}),
                .fragment_valid(fv), .fragment_ready(frag_ready[g]),
                .fragment_x(fx), .fragment_y(fy),
                .fragment_depth(fz), .fragment_color(fcol),
                .done(strips_done[g])
            );

            rf_line_buffer #(
                .LINE_WIDTH(STRIP_WIDTH),
                .RENDER_HEIGHT(RENDER_HEIGHT),
                .COLOR_WIDTH(COLOR_WIDTH),
                .DEPTH_MODE(DEPTH_MODE),
                .BACKGROUND_COLOR(BACKGROUND_COLOR)
            ) u_lbuf (
                .clk(clk), .rst(rst), .cancel(frame_tick),
                .line_start(start_line), .line_start_ready(cache_ready[g]),
                .render_y(render_y), .line_finish(finish_line),
                .line_ready(line_ready[g]), .ready_y(),
                .fragment_valid(aux_sel ? (aux_frag_valid && aux_hit) : fv),
                .fragment_ready(frag_ready[g]),
                .fragment_x(local_fx),
                .fragment_y(aux_sel ? aux_frag_y : fy),
                .fragment_depth(aux_sel ? aux_frag_depth : fz),
                .fragment_color(aux_sel ? aux_frag_color : fcol),
                .line_tick(publish),
                .display_y(disp_y),
                .display_read_enable(read_this_strip),
                .display_read_x(local_rx),
                .display_read_valid(),
                .display_color(strip_color[g]),
                .line_overflow(strip_overflow[g])
            );
        end
    endgenerate

    // Register pixel_x strip selector by 1 cycle to align with synchronous BRAM read!
    // Wait: let's check alignment! In rf_line_buffer, display_read_x is sampled on posedge clk,
    // and display_color updates after that posedge. So during pixel_x (which changes every 4 clks
    // in source_ce, or every 1 clk in 1-clk scan), registering strip_sel aligns 1:1 with BRAM latency!
    reg [3:0] strip_sel_q;
    integer s_idx;
    always @(posedge clk) begin
        if (rst) begin
            strip_sel_q <= 4'd0;
        end else begin
            strip_sel_q <= 4'd0;
            for (s_idx = 0; s_idx < NUM_STRIPS; s_idx = s_idx + 1) begin
                if (pixel_x >= s_idx * STRIP_WIDTH && pixel_x < (s_idx + 1) * STRIP_WIDTH)
                    strip_sel_q <= s_idx[3:0];
            end
        end
    end

    always @* begin
        scene_color = strip_color[0];
        for (s_idx = 0; s_idx < NUM_STRIPS; s_idx = s_idx + 1) begin
            if (strip_sel_q == s_idx[3:0])
                scene_color = strip_color[s_idx];
        end
    end
endmodule
