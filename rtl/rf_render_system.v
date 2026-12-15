`timescale 1ns/1ps
`include "rf_defs.vh"
`include "rf_profiles.vh"

// ============================================================================
// rf_render_system: General-Purpose 7-Series FPGA Image Rendering Framework Top
// ============================================================================
// Complete end-to-end framebuffer-free 2D/2.5D/3D hardware rendering pipeline:
//   [rf_geometry_pipeline OR External Triangle Stream]
//     -> [rf_raster_engine (N parallel strips + BRAM Z/Color line buffers)]
//     -> [rf_compositor (Background < Scene < Render-Domain Overlay)]
//     -> [rf_post_process (Exposure Gain + Optional Radial Vignette/Fog)]
//     -> [rf_scanout_bridge (Dual-Clock Gray-Coded BRAM Row-FIFO + 1x/2x Scale)]
//     -> [Pixel-Domain Native Overlay Hook / Test Pattern]
//     -> [rf_video_timing (VGA / SVGA / XGA / 720p / SXGA Pin Registers)]
//
// Adapts across the entire AMD/Xilinx 7-Series family via FPGA_PROFILE:
//   - RF_PROFILE_MINIMAL   : 1 strip,  256 tris  (Artix-7 15T/25T, Spartan-7 S25, Z7010)
//   - RF_PROFILE_COMPACT   : 2 strips, 256 tris  (Artix-7 35T/50T, Spartan-7 S50)
//   - RF_PROFILE_BALANCED  : 4 strips, 512 tris  (Artix-7 75T/100T, Z7020)
//   - RF_PROFILE_HIGH_PERF : 8 strips, 1024 tris (Artix-7 200T, Kintex-7 70T/160T)
module rf_render_system #(
    // Target FPGA profile & optional explicit resource overrides
    parameter integer FPGA_PROFILE            = `RF_PROFILE_BALANCED,
    parameter integer OVERRIDE_NUM_STRIPS     = 0,  // 0 = derive from FPGA_PROFILE
    parameter integer OVERRIDE_TRI_CAPACITY   = 0,  // 0 = derive from FPGA_PROFILE
    parameter integer OVERRIDE_VTX_ADDR_BITS  = 0,  // 0 = derive from FPGA_PROFILE

    // Render resolution & color format
    parameter integer RENDER_WIDTH            = 640,
    parameter integer RENDER_HEIGHT           = 480,
    parameter integer COLOR_WIDTH             = `RF_COLOR_RGB444,
    parameter [COLOR_WIDTH-1:0] BACKGROUND_COLOR = {COLOR_WIDTH{1'b0}},
    parameter [COLOR_WIDTH-1:0] BORDER_COLOR     = {COLOR_WIDTH{1'b0}},

    // Video output standard & scanout scaling
    parameter integer VIDEO_MODE              = `RF_VIDEO_SXGA_1280X1024,
    parameter integer SCALE_X                 = 0,  // 0 = auto (2 for HD/SXGA, 1 otherwise)
    parameter integer SCALE_Y                 = 0,  // 0 = auto (2 for SXGA, 1 otherwise)
    parameter integer VIEWPORT_X0             = -1, // -1 = auto-center
    parameter integer VIEWPORT_Y0             = -1, // -1 = auto-center
    parameter integer PREP_CYCLES             = 45000,
    parameter integer SOURCE_H_BLANK          = 128,
    parameter integer META_WORDS              = 4,

    // Clocking & reset configuration (7-Series MMCME2_BASE)
    parameter integer RST_ACTIVE_LOW          = 1,
    parameter integer CUSTOM_MMCM             = 0,
    parameter real    CLKIN_PERIOD_NS         = 10.0,
    parameter integer DIVCLK_DIVIDE           = 5,
    parameter real    CLKFBOUT_MULT_F         = 54.0,
    parameter real    CLKOUT0_DIVIDE_F        = 10.0,
    parameter integer SIM_BYPASS_MMCM         = 0,

    // Geometry & raster pipeline options
    parameter integer USE_EXTERNAL_TRI_STREAM = 0,
    parameter integer TRI_ADDR_BITS           = 10,
    parameter integer MESH_READ_LATENCY       = 0,
    parameter integer CULL_MODE               = `RF_CULL_BACK_CCW,
    parameter integer DEPTH_MODE              = `RF_DEPTH_LESS,
    parameter integer CAMERA_DISTANCE         = 2048,
    parameter integer SCALE_NUM               = 72,
    parameter integer SCALE_DEN               = 100,
    parameter integer ENABLE_VIGNETTE         = 1,
    parameter integer ENABLE_AUX_PASS         = 0
) (
    // Board clock & reset
    input  wire sys_clk,
    input  wire sys_rst_in,

    // Derived clock/reset & frame sync outputs for user application logic
    output wire render_clk,
    output wire render_rst,
    output wire pixel_clk,
    output wire pixel_rst,
    output wire mmcm_locked,
    output wire frame_tick,
    output wire frame_boundary,

    // Mode & post-processing controls (render_clk domain)
    input  wire                   test_pattern_en,
    input  wire [4:0]             display_gain,
    input  wire                   vignette_enable,
    input  wire [9:0]             focus_x,
    input  wire [9:0]             focus_y,
    input  wire [META_WORDS*COLOR_WIDTH-1:0] frame_meta_in,

    // Generic 3D Mesh Interface (used when USE_EXTERNAL_TRI_STREAM == 0)
    input  wire [9*`RF_COEFF_WIDTH-1:0]      model_matrix,
    input  wire signed [`RF_COORD_WIDTH-1:0] model_tx, model_ty, model_tz,
    input  wire [9*`RF_COEFF_WIDTH-1:0]      camera_matrix,
    input  wire signed [`RF_COORD_WIDTH-1:0] camera_tx, camera_ty, camera_tz,
    input  wire [((OVERRIDE_VTX_ADDR_BITS > 0) ? OVERRIDE_VTX_ADDR_BITS : `RF_PROFILE_VTX_BITS(FPGA_PROFILE)):0] mesh_vertex_count,
    input  wire [TRI_ADDR_BITS:0]            mesh_tri_count,
    output wire [((OVERRIDE_VTX_ADDR_BITS > 0) ? OVERRIDE_VTX_ADDR_BITS : `RF_PROFILE_VTX_BITS(FPGA_PROFILE))-1:0] vtx_addr,
    input  wire signed [`RF_COORD_WIDTH-1:0] vtx_x, vtx_y, vtx_z,
    output wire [TRI_ADDR_BITS-1:0]          tri_addr,
    input  wire [((OVERRIDE_VTX_ADDR_BITS > 0) ? OVERRIDE_VTX_ADDR_BITS : `RF_PROFILE_VTX_BITS(FPGA_PROFILE))-1:0] tri_i0, tri_i1, tri_i2,
    input  wire [`RF_MAT_WIDTH-1:0]          tri_in_material,
    input  wire [`RF_ATTR_WIDTH-1:0]         tri_in_attr,

    // External Projected Triangle Stream (used when USE_EXTERNAL_TRI_STREAM == 1)
    input  wire                              ext_tri_valid,
    output wire                              ext_tri_ready,
    input  wire                              ext_tri_frame_done,
    input  wire signed [`RF_COORD_WIDTH-1:0] ext_tri_x0, ext_tri_y0, ext_tri_z0,
    input  wire signed [`RF_COORD_WIDTH-1:0] ext_tri_x1, ext_tri_y1, ext_tri_z1,
    input  wire signed [`RF_COORD_WIDTH-1:0] ext_tri_x2, ext_tri_y2, ext_tri_z2,
    input  wire [`RF_MAT_WIDTH-1:0]          ext_tri_material,
    input  wire [`RF_ATTR_WIDTH-1:0]         ext_tri_attr,

    // Optional Auxiliary Z-Buffered Fragment Injector (ENABLE_AUX_PASS == 1)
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

    // Render-domain 2D/Overlay hook (aligned to render_x/render_y)
    output wire [9:0]                        render_x,
    output wire [9:0]                        render_y,
    output wire                              render_active,
    input  wire                              render_ovl_valid,
    input  wire [COLOR_WIDTH-1:0]            render_ovl_color,

    // Pixel-domain native HD overlay hook (aligned to disp_x/disp_y, 4-clock latency)
    output wire [11:0]                       disp_x,
    output wire [11:0]                       disp_y,
    output wire [META_WORDS*COLOR_WIDTH-1:0] display_meta,
    output wire                              display_ready,
    input  wire                              pix_ovl_valid,
    input  wire [COLOR_WIDTH-1:0]            pix_ovl_color,

    // Physical Video Output Interface (pixel_clk domain)
    output wire                              video_hsync,
    output wire                              video_vsync,
    output wire                              video_de,
    output wire [COLOR_WIDTH-1:0]            video_color,

    // Telemetry & status (render_clk domain)
    output wire                              scene_ready,
    output wire                              frame_published,
    output wire                              line_overflow,
    output wire                              cache_overflow,
    output wire [15:0]                       last_max_line_cycles,
    output wire [((OVERRIDE_TRI_CAPACITY > 0) ? $clog2(OVERRIDE_TRI_CAPACITY) : $clog2(`RF_PROFILE_TRI_CAP(FPGA_PROFILE))):0] frame_tri_count
);
    // Resolve profile parameters
    localparam integer EFF_STRIPS   = (OVERRIDE_NUM_STRIPS > 0)   ? OVERRIDE_NUM_STRIPS   : `RF_PROFILE_STRIPS(FPGA_PROFILE);
    localparam integer EFF_TRI_CAP  = (OVERRIDE_TRI_CAPACITY > 0) ? OVERRIDE_TRI_CAPACITY : `RF_PROFILE_TRI_CAP(FPGA_PROFILE);
    localparam integer EFF_VTX_BITS = (OVERRIDE_VTX_ADDR_BITS > 0)? OVERRIDE_VTX_ADDR_BITS: `RF_PROFILE_VTX_BITS(FPGA_PROFILE);

    // Resolve standard display geometry from VIDEO_MODE
    localparam integer DISP_H_ACTIVE =
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 640  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 800  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 1024 : 1280;
    localparam integer DISP_V_ACTIVE =
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 480  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 600  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 768  :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 720  : 1024;
    localparam integer DISP_H_TOTAL =
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 800  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 1056 :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 1344 :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 1650 : 1688;
    localparam integer DISP_V_TOTAL =
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 525  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 628  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 806  :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 750  : 1066;

    localparam integer EFF_SCALE_X = (SCALE_X > 0) ? SCALE_X :
        ((DISP_H_ACTIVE >= 2 * RENDER_WIDTH) ? 2 : 1);
    localparam integer EFF_SCALE_Y = (SCALE_Y > 0) ? SCALE_Y :
        ((DISP_V_ACTIVE >= 2 * RENDER_HEIGHT) ? 2 : 1);

    // ------------------------------------------------------------------------
    // 1. 7-Series Clocking & Reset Synchronization
    // ------------------------------------------------------------------------
    wire sys_rst_sync;
    rf_reset_sync #(.ACTIVE_LOW(RST_ACTIVE_LOW)) u_sys_rst (
        .clk(sys_clk), .async_rst(sys_rst_in), .rst(sys_rst_sync)
    );

    assign render_clk = sys_clk;

    rf_clock_7series #(
        .VIDEO_MODE(VIDEO_MODE),
        .CUSTOM_MMCM(CUSTOM_MMCM),
        .CLKIN_PERIOD_NS(CLKIN_PERIOD_NS),
        .DIVCLK_DIVIDE(DIVCLK_DIVIDE),
        .CLKFBOUT_MULT_F(CLKFBOUT_MULT_F),
        .CLKOUT0_DIVIDE_F(CLKOUT0_DIVIDE_F),
        .SIM_BYPASS_MMCM(SIM_BYPASS_MMCM)
    ) u_clocking (
        .sys_clk(sys_clk),
        .sys_rst(sys_rst_sync),
        .pixel_clk(pixel_clk),
        .pixel_rst(pixel_rst),
        .render_rst(render_rst),
        .mmcm_locked(mmcm_locked)
    );

    // ------------------------------------------------------------------------
    // 2. Geometry Stage (Internal Mesh Pipeline OR External Triangle Stream)
    // ------------------------------------------------------------------------
    wire                              tri_valid, tri_ready, tri_frame_done;
    wire signed [`RF_COORD_WIDTH-1:0] tri_x0, tri_y0, tri_z0;
    wire signed [`RF_COORD_WIDTH-1:0] tri_x1, tri_y1, tri_z1;
    wire signed [`RF_COORD_WIDTH-1:0] tri_x2, tri_y2, tri_z2;
    wire [`RF_MAT_WIDTH-1:0]          tri_material;
    wire [`RF_ATTR_WIDTH-1:0]         tri_attr;

    generate
        if (USE_EXTERNAL_TRI_STREAM) begin : g_ext_geo
            assign vtx_addr      = {EFF_VTX_BITS{1'b0}};
            assign tri_addr      = {TRI_ADDR_BITS{1'b0}};
            assign tri_valid     = ext_tri_valid;
            assign ext_tri_ready = tri_ready;
            assign tri_frame_done = ext_tri_frame_done;
            assign tri_x0        = ext_tri_x0;
            assign tri_y0        = ext_tri_y0;
            assign tri_z0        = ext_tri_z0;
            assign tri_x1        = ext_tri_x1;
            assign tri_y1        = ext_tri_y1;
            assign tri_z1        = ext_tri_z1;
            assign tri_x2        = ext_tri_x2;
            assign tri_y2        = ext_tri_y2;
            assign tri_z2        = ext_tri_z2;
            assign tri_material  = ext_tri_material;
            assign tri_attr      = ext_tri_attr;
        end else begin : g_int_geo
            assign ext_tri_ready = 1'b0;
            rf_geometry_pipeline #(
                .VERTEX_ADDR_BITS(EFF_VTX_BITS),
                .TRI_ADDR_BITS(TRI_ADDR_BITS),
                .MESH_READ_LATENCY(MESH_READ_LATENCY),
                .PIPELINED(1),
                .CULL_MODE(CULL_MODE),
                .CAMERA_DISTANCE(CAMERA_DISTANCE),
                .SCALE_NUM(SCALE_NUM),
                .SCALE_DEN(SCALE_DEN)
            ) u_geometry (
                .clk(render_clk),
                .rst(render_rst),
                .frame_tick(frame_tick),
                .model_matrix(model_matrix),
                .model_tx(model_tx), .model_ty(model_ty), .model_tz(model_tz),
                .camera_matrix(camera_matrix),
                .camera_tx(camera_tx), .camera_ty(camera_ty), .camera_tz(camera_tz),
                .mesh_vertex_count(mesh_vertex_count),
                .mesh_tri_count(mesh_tri_count),
                .vtx_addr(vtx_addr),
                .vtx_x(vtx_x), .vtx_y(vtx_y), .vtx_z(vtx_z),
                .tri_addr(tri_addr),
                .tri_i0(tri_i0), .tri_i1(tri_i1), .tri_i2(tri_i2),
                .tri_in_material(tri_in_material),
                .tri_in_attr(tri_in_attr),
                .busy(),
                .prep_timeout(),
                .tri_valid(tri_valid),
                .tri_ready(tri_ready),
                .tri_frame_done(tri_frame_done),
                .tri_x0(tri_x0), .tri_y0(tri_y0), .tri_z0(tri_z0),
                .tri_x1(tri_x1), .tri_y1(tri_y1), .tri_z1(tri_z1),
                .tri_x2(tri_x2), .tri_y2(tri_y2), .tri_z2(tri_z2),
                .tri_material(tri_material), .tri_attr(tri_attr)
            );
        end
    endgenerate

    // ------------------------------------------------------------------------
    // 3. Scalable Parallel Strip Rasterization Engine
    // ------------------------------------------------------------------------
    wire line_tick, source_ce, next_line_ready, frame_draw;
    wire [COLOR_WIDTH-1:0] scene_color;

    rf_raster_engine #(
        .RENDER_WIDTH(RENDER_WIDTH),
        .RENDER_HEIGHT(RENDER_HEIGHT),
        .NUM_STRIPS(EFF_STRIPS),
        .TRI_CAPACITY(EFF_TRI_CAP),
        .COLOR_WIDTH(COLOR_WIDTH),
        .DEPTH_MODE(DEPTH_MODE),
        .BACKGROUND_COLOR(BACKGROUND_COLOR),
        .ENABLE_AUX_PASS(ENABLE_AUX_PASS)
    ) u_raster (
        .clk(render_clk),
        .rst(render_rst),
        .frame_tick(frame_tick),
        .frame_boundary(frame_boundary),
        .line_tick(line_tick),
        .pixel_x(render_x),
        .pixel_y(render_y),
        .video_active(render_active),
        .tri_valid(tri_valid),
        .tri_ready(tri_ready),
        .tri_frame_done(tri_frame_done),
        .tri_x0(tri_x0), .tri_y0(tri_y0), .tri_z0(tri_z0),
        .tri_x1(tri_x1), .tri_y1(tri_y1), .tri_z1(tri_z1),
        .tri_x2(tri_x2), .tri_y2(tri_y2), .tri_z2(tri_z2),
        .tri_material(tri_material), .tri_attr(tri_attr),
        .aux_line_start(aux_line_start),
        .aux_render_y(aux_render_y),
        .aux_cancel(aux_cancel),
        .aux_request_ready(aux_request_ready),
        .aux_frag_valid(aux_frag_valid),
        .aux_frag_ready(aux_frag_ready),
        .aux_frag_x(aux_frag_x), .aux_frag_y(aux_frag_y),
        .aux_frag_depth(aux_frag_depth), .aux_frag_color(aux_frag_color),
        .aux_line_done(aux_line_done),
        .scene_color(scene_color),
        .scene_ready(scene_ready),
        .frame_published(frame_published),
        .frame_draw(frame_draw),
        .next_line_ready(next_line_ready),
        .line_overflow(line_overflow),
        .cache_overflow(cache_overflow),
        .last_max_line_cycles(last_max_line_cycles),
        .frame_tri_count(frame_tri_count)
    );

    // ------------------------------------------------------------------------
    // 4. Compositor & Post-Processing (render_clk domain)
    // ------------------------------------------------------------------------
    reg [4:0]  gain_frame;
    reg        vig_frame;
    reg [9:0]  focus_x_frame, focus_y_frame;

    always @(posedge render_clk) begin
        if (render_rst) begin
            gain_frame    <= 5'd16;
            vig_frame     <= 1'b0;
            focus_x_frame <= RENDER_WIDTH / 2;
            focus_y_frame <= RENDER_HEIGHT / 2;
        end else if (frame_tick) begin
            gain_frame    <= display_gain;
            vig_frame     <= vignette_enable;
            focus_x_frame <= focus_x;
            focus_y_frame <= focus_y;
        end
    end

    wire [COLOR_WIDTH-1:0] comp_color;
    wire                   comp_valid;

    rf_compositor #(.COLOR_WIDTH(COLOR_WIDTH)) u_compositor (
        .rst(render_rst),
        .video_active(render_active),
        .background_color(BACKGROUND_COLOR),
        .scene_valid(frame_draw),
        .scene_color(scene_color),
        .overlay_valid(render_ovl_valid),
        .overlay_color(render_ovl_color),
        .render_color(comp_color),
        .render_valid(comp_valid)
    );

    wire [COLOR_WIDTH-1:0] post_color;
    wire                   post_valid;

    rf_post_process #(
        .COLOR_WIDTH(COLOR_WIDTH),
        .ENABLE_VIGNETTE(ENABLE_VIGNETTE),
        .FOG_COLOR(BACKGROUND_COLOR)
    ) u_post (
        .clk(render_clk),
        .rst(render_rst),
        .in_valid(comp_valid),
        .pixel_x(render_x),
        .pixel_y(render_y),
        .color_in(comp_color),
        .display_gain(gain_frame),
        .vignette_enable(vig_frame),
        .focus_x(focus_x_frame),
        .focus_y(focus_y_frame),
        .out_valid(post_valid),
        .color_out(post_color)
    );

    // ------------------------------------------------------------------------
    // 5. Dual-Clock Asynchronous Row-FIFO Scanout Bridge & Video Timing
    // ------------------------------------------------------------------------
    wire [COLOR_WIDTH-1:0] bridge_color, pattern_color, final_pixel_color;
    wire                   bridge_scene_valid;

    rf_scanout_bridge #(
        .RENDER_WIDTH(RENDER_WIDTH),
        .RENDER_HEIGHT(RENDER_HEIGHT),
        .DISP_H_ACTIVE(DISP_H_ACTIVE),
        .DISP_V_ACTIVE(DISP_V_ACTIVE),
        .DISP_H_TOTAL(DISP_H_TOTAL),
        .DISP_V_TOTAL(DISP_V_TOTAL),
        .SCALE_X(EFF_SCALE_X),
        .SCALE_Y(EFF_SCALE_Y),
        .VIEWPORT_X0(VIEWPORT_X0),
        .VIEWPORT_Y0(VIEWPORT_Y0),
        .COLOR_WIDTH(COLOR_WIDTH),
        .PREP_CYCLES(PREP_CYCLES),
        .SOURCE_H_BLANK(SOURCE_H_BLANK),
        .META_WORDS(META_WORDS),
        .BORDER_COLOR(BORDER_COLOR)
    ) u_bridge (
        .render_clk(render_clk),
        .render_rst(render_rst),
        .source_x(render_x),
        .source_y(render_y),
        .source_ce(source_ce),
        .source_active(render_active),
        .frame_tick(frame_tick),
        .frame_boundary(frame_boundary),
        .line_tick(line_tick),
        .source_color(post_color),
        .source_valid(post_valid),
        .next_line_ready(next_line_ready),
        .source_meta(frame_meta_in),
        .pixel_clk(pixel_clk),
        .pixel_rst(pixel_rst),
        .disp_x(disp_x),
        .disp_y(disp_y),
        .pixel_color(bridge_color),
        .pixel_scene_valid(bridge_scene_valid),
        .display_meta(display_meta),
        .display_ready(display_ready)
    );

    rf_video_test_pattern #(
        .H_ACTIVE(DISP_H_ACTIVE),
        .V_ACTIVE(DISP_V_ACTIVE),
        .COLOR_WIDTH(COLOR_WIDTH)
    ) u_pattern (
        .pixel_clk(pixel_clk),
        .x(disp_x),
        .y(disp_y),
        .pattern_color(pattern_color)
    );

    // Sync test_pattern_en into pixel_clk domain
    (* ASYNC_REG = "TRUE" *) reg [1:0] pat_sync;
    always @(posedge pixel_clk) begin
        if (pixel_rst)
            pat_sync <= 2'b00;
        else
            pat_sync <= {pat_sync[0], test_pattern_en};
    end

    assign final_pixel_color = pat_sync[1]   ? pattern_color :
                               pix_ovl_valid ? pix_ovl_color :
                                               bridge_color;

    rf_video_timing #(
        .VIDEO_MODE(VIDEO_MODE),
        .COLOR_WIDTH(COLOR_WIDTH),
        .PIPE_DELAY(4)
    ) u_timing (
        .pixel_clk(pixel_clk),
        .pixel_rst(pixel_rst),
        .pixel_color(final_pixel_color),
        .x(disp_x),
        .y(disp_y),
        .active_raw(),
        .vblank_start(),
        .hsync(video_hsync),
        .vsync(video_vsync),
        .de(video_de),
        .video_color(video_color)
    );
endmodule
