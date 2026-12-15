`timescale 1ns/1ps
`include "rf_defs.vh"

// Independent horizontal screen strip rasterizer.
// Stores preprocessed triangle setup records in Block RAM and bounding boxes in
// Distributed RAM for 1-cycle rejection of triangles outside [X0, X0+STRIP_WIDTH-1]
// or outside the active scanline. Includes either the built-in rf_shader_lut or an
// external pluggable fragment shader hook (USE_EXT_SHADER=1).
module rf_raster_strip #(
    parameter integer X0                 = 0,
    parameter integer STRIP_WIDTH        = 160,
    parameter integer RENDER_WIDTH       = 640,
    parameter integer RENDER_HEIGHT      = 480,
    parameter integer TRI_CAPACITY       = 512,
    parameter integer COLOR_WIDTH        = `RF_COLOR_RGB444,
    parameter integer USE_EXT_SHADER     = 0,
    parameter integer SHADER_DRAIN_CYCS  = 3
) (
    input  wire clk,
    input  wire rst,
    input  wire cancel,
    input  wire start,
    input  wire [9:0] row,

    // Broadcast triangle setup cache write port (during vertical blanking)
    input  wire cache_write,
    input  wire [$clog2(TRI_CAPACITY)-1:0] cache_index,
    input  wire [`RF_SETUP_RECORD_W-1:0]   cache_payload,
    input  wire [$clog2(TRI_CAPACITY):0]   triangle_count,

    // Optional external fragment shader interface (active when USE_EXT_SHADER=1)
    output wire                              ext_frag_valid,
    input  wire                              ext_frag_ready,
    output wire [9:0]                        ext_frag_x, ext_frag_y,
    output wire signed [`RF_COORD_WIDTH-1:0] ext_frag_depth,
    output wire [`RF_MAT_WIDTH-1:0]          ext_frag_material,
    output wire [`RF_ATTR_WIDTH-1:0]         ext_frag_attr,

    input  wire                              ext_shade_valid,
    output wire                              ext_shade_ready,
    input  wire [9:0]                        ext_shade_x, ext_shade_y,
    input  wire signed [`RF_COORD_WIDTH-1:0] ext_shade_depth,
    input  wire [COLOR_WIDTH-1:0]            ext_shade_color,

    // Shaded fragment output to strip line_buffer
    output wire                              fragment_valid,
    input  wire                              fragment_ready,
    output wire [9:0]                        fragment_x, fragment_y,
    output wire signed [`RF_COORD_WIDTH-1:0] fragment_depth,
    output wire [COLOR_WIDTH-1:0]            fragment_color,
    output reg                               done
);
    localparam A      = `RF_AREA_WIDTH;
    localparam S      = `RF_EDGE_STEP_WIDTH;
    localparam P      = `RF_SETUP_RECORD_W;
    localparam ADDR_W = $clog2(TRI_CAPACITY);

    localparam [2:0]
        S_IDLE    = 3'd0,
        S_SCAN    = 3'd1,
        S_LOAD    = 3'd2,
        S_REQUEST = 3'd3,
        S_RASTER  = 3'd4,
        S_DRAIN   = 3'd5;

    reg [2:0] state;
    reg [ADDR_W:0] index;
    reg [3:0] drain;

    (* ram_style = "block" *)       reg [P-1:0] records [0:TRI_CAPACITY-1];
    (* ram_style = "distributed" *) reg [39:0]  bounds  [0:TRI_CAPACITY-1];
    reg [P-1:0] record_q;

    wire [9:0] bx0, bx1, by0, by1;
    assign {bx0, bx1, by0, by1} = bounds[index[ADDR_W-1:0]];
    wire hit = (bx1 >= X0) && (bx0 < X0 + STRIP_WIDTH) && (row >= by0) && (row <= by1);

    always @(posedge clk) begin
        if (cache_write) begin
            records[cache_index] <= cache_payload;
            bounds[cache_index]  <= cache_payload[P-1 -: 40];
        end
        if ((state == S_SCAN) && (index < triangle_count) && hit)
            record_q <= records[index[ADDR_W-1:0]];
    end

    wire [9:0] min_x, max_x, min_y, max_y;
    wire [3*A-1:0] origins;
    wire [3*S-1:0] sx, sy;
    wire [2:0] inclusive;
    wire [A-1:0] area;
    wire [3*`RF_COORD_WIDTH-1:0] anchor;
    wire signed [A-1:0] dx, dy;
    wire [`RF_MAT_WIDTH-1:0]  material;
    wire [`RF_ATTR_WIDTH-1:0] attr;

    assign {min_x, max_x, min_y, max_y, origins, sx, sy, inclusive,
            area, anchor, dx, dy, material, attr} = record_q;

    wire request_ready, raster_done;
    wire rv, rr;
    wire [9:0] rx, ry;
    wire signed [`RF_COORD_WIDTH-1:0] rz;
    wire [`RF_MAT_WIDTH-1:0]  rm;
    wire [`RF_ATTR_WIDTH-1:0] ra;

    rf_scanline_raster #(
        .RENDER_WIDTH(RENDER_WIDTH),
        .RENDER_HEIGHT(RENDER_HEIGHT),
        .CLIP_MIN_X(X0),
        .CLIP_MAX_X(X0 + STRIP_WIDTH - 1)
    ) u_raster (
        .clk(clk), .rst(rst), .cancel(cancel),
        .request_valid(state == S_REQUEST),
        .request_ready(request_ready),
        .line_y(row),
        .setup_visible(1'b1),
        .min_x(min_x), .max_x(max_x), .min_y(min_y), .max_y(max_y),
        .edge_origin(origins),
        .edge_step_x(sx), .edge_step_y(sy),
        .edge_inclusive(inclusive),
        .area(area), .depth_anchor(anchor),
        .depth_dx(dx), .depth_dy(dy),
        .setup_material(material), .setup_attr(attr),
        .fragment_valid(rv), .fragment_ready(rr),
        .fragment_x(rx), .fragment_y(ry), .fragment_depth(rz),
        .fragment_material(rm), .fragment_attr(ra),
        .raster_done(raster_done)
    );

    assign ext_frag_valid    = rv;
    assign ext_frag_x        = rx;
    assign ext_frag_y        = ry;
    assign ext_frag_depth    = rz;
    assign ext_frag_material = rm;
    assign ext_frag_attr     = ra;
    assign ext_shade_ready   = fragment_ready;

    generate
        if (USE_EXT_SHADER) begin : g_ext_shader
            assign rr             = ext_frag_ready;
            assign fragment_valid = ext_shade_valid;
            assign fragment_x     = ext_shade_x;
            assign fragment_y     = ext_shade_y;
            assign fragment_depth = ext_shade_depth;
            assign fragment_color = ext_shade_color;
        end else begin : g_int_shader
            rf_shader_lut #(.COLOR_WIDTH(COLOR_WIDTH)) u_shader (
                .clk(clk), .rst(rst), .cancel(cancel),
                .fragment_valid(rv), .fragment_ready(rr),
                .fragment_x(rx), .fragment_y(ry), .fragment_depth(rz),
                .fragment_material(rm), .fragment_attr(ra),
                .shade_valid(fragment_valid), .shade_ready(fragment_ready),
                .shade_x(fragment_x), .shade_y(fragment_y),
                .shade_depth(fragment_depth), .shade_color(fragment_color)
            );
        end
    endgenerate

    always @(posedge clk) begin
        if (rst || cancel) begin
            state <= S_IDLE;
            done  <= 1'b0;
            index <= 0;
            drain <= 4'd0;
        end else begin
            case (state)
                S_IDLE: if (start) begin
                    state <= S_SCAN;
                    index <= 0;
                    done  <= 1'b0;
                end
                S_SCAN: if (index == triangle_count) begin
                    state <= S_IDLE;
                    done  <= 1'b1;
                end else if (hit) begin
                    state <= S_LOAD;
                end else begin
                    index <= index + 1'b1;
                end
                S_LOAD:    state <= S_REQUEST;
                S_REQUEST: if (request_ready) state <= S_RASTER;
                S_RASTER:  if (raster_done) begin
                    state <= S_DRAIN;
                    drain <= 4'd0;
                end
                S_DRAIN: if (drain == SHADER_DRAIN_CYCS[3:0]) begin
                    index <= index + 1'b1;
                    state <= S_SCAN;
                end else begin
                    drain <= drain + 4'd1;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
