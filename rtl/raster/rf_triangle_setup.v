`timescale 1ns/1ps
`include "rf_defs.vh"

// Fully parameterized 6-stage pipelined triangle setup engine.
// Evaluates pixel-center (x+0.5, y+0.5) edge equations, clips bounding boxes
// to [0, RENDER_WIDTH-1] x [0, RENDER_HEIGHT-1], computes top-left tie-breaking
// flags, and derives exact depth-plane gradients (depth_dx, depth_dy) / area.
module rf_triangle_setup #(
    parameter integer RENDER_WIDTH  = 640,
    parameter integer RENDER_HEIGHT = 480
) (
    input  wire clk,
    input  wire rst,
    input  wire tri_valid,
    `RF_TRI_PAYLOAD_PORTS(input),

    output wire setup_valid,
    output reg  setup_visible,
    output reg  [9:0] min_x, max_x, min_y, max_y,
    output reg  [`RF_MAT_WIDTH-1:0]  setup_material,
    output reg  [`RF_ATTR_WIDTH-1:0] setup_attr,

    // Edge i is opposite vertex i, with edge 0 in the least-significant lane.
    output wire [3*`RF_AREA_WIDTH-1:0]      edge_origin,
    output wire [3*`RF_EDGE_STEP_WIDTH-1:0] edge_step_x, edge_step_y,
    output wire [2:0]                       edge_inclusive,

    // At raw coordinates (x, y), z = z0 + (depth_dx*(x-x0) + depth_dy*(y-y0)) / area.
    output reg  [`RF_AREA_WIDTH-1:0]        area,
    output reg  [3*`RF_COORD_WIDTH-1:0]     depth_anchor,
    output reg  signed [`RF_AREA_WIDTH-1:0] depth_dx, depth_dy
);
    localparam integer CENTER_X = RENDER_WIDTH / 2;
    localparam integer CENTER_Y = RENDER_HEIGHT / 2;

    localparam W       = `RF_COORD_WIDTH;
    localparam FRAC    = `RF_COORD_FRAC;
    localparam DELTA   = `RF_DELTA_WIDTH;
    localparam PRODUCT = 2 * DELTA;
    localparam AREA    = `RF_AREA_WIDTH;
    localparam STEP    = `RF_EDGE_STEP_WIDTH;
    localparam VERTEX  = 3 * W;
    localparam TAG     = `RF_MAT_WIDTH + `RF_ATTR_WIDTH;
    localparam HALF    = 1 << (FRAC - 1);
    localparam META    = 1 + 40 + TAG + VERTEX;

    reg [5:0] valid_pipe;
    assign setup_valid = valid_pipe[5];

    reg [VERTEX-1:0] vertex [0:2];
    reg [TAG-1:0]    tag;
    wire signed [W-1:0] x [0:2];
    wire signed [W-1:0] y [0:2];

    function signed [W-1:0] min_coord;
        input signed [W-1:0] a, b;
        begin min_coord = (a < b) ? a : b; end
    endfunction

    function signed [W-1:0] max_coord;
        input signed [W-1:0] a, b;
        begin max_coord = (a > b) ? a : b; end
    endfunction

    function signed [11:0] pixel_bound;
        input signed [W-1:0] coord;
        input integer center, bias;
        reg signed [W:0] biased;
        begin
            biased = coord + ((center << FRAC) + bias);
            pixel_bound = biased >>> FRAC;
        end
    endfunction

    function [9:0] clip_pixel;
        input signed [11:0] pixel;
        input integer last_pixel;
        begin
            if (pixel < 0)
                clip_pixel = 10'd0;
            else if (pixel > last_pixel)
                clip_pixel = last_pixel[9:0];
            else
                clip_pixel = pixel[9:0];
        end
    endfunction

    function signed [W-1:0] pixel_center;
        input [9:0] pixel;
        input integer center;
        begin
            pixel_center = (($signed({1'b0, pixel}) - center) <<< FRAC) + HALF;
        end
    endfunction

    reg [VERTEX-1:0] anchor_1;
    reg signed [W-1:0] left_1, right_1, top_1, bottom_1;
    reg [TAG-1:0] tag_1;

    wire signed [11:0] raw_min_x = pixel_bound(left_1,   CENTER_X, HALF - 1);
    wire signed [11:0] raw_max_x = pixel_bound(right_1,  CENTER_X, -HALF);
    wire signed [11:0] raw_min_y = pixel_bound(top_1,    CENTER_Y, HALF - 1);
    wire signed [11:0] raw_max_y = pixel_bound(bottom_1, CENTER_Y, -HALF);

    wire box_visible = (raw_min_x <= raw_max_x) && (raw_min_y <= raw_max_y) &&
                       (raw_max_x >= 0) && (raw_max_y >= 0) &&
                       (raw_min_x < RENDER_WIDTH) && (raw_min_y < RENDER_HEIGHT);

    wire [9:0] clipped_min_x = clip_pixel(raw_min_x, RENDER_WIDTH - 1);
    wire [9:0] clipped_min_y = clip_pixel(raw_min_y, RENDER_HEIGHT - 1);

    wire signed [AREA-1:0] signed_area;
    rf_face_cull #(.PIPELINED(1), .CULL_MODE(`RF_CULL_BACK_CCW)) u_face_cull (
        .clk(clk),
        .tri_x0(x[0]), .tri_y0(y[0]),
        .tri_x1(x[1]), .tri_y1(y[1]),
        .tri_x2(x[2]), .tri_y2(y[2]),
        .visible(),
        .signed_area(signed_area)
    );

    reg [META-1:0] meta_2, meta_3, meta_4;
    wire box_visible_4 = meta_4[META-1];
    reg signed [AREA-1:0] signed_area_3;
    reg [AREA-1:0] area_4;
    reg front_4;
    reg [9:0] first_x_2, first_y_2;
    wire signed [W-1:0] origin_x = pixel_center(first_x_2, CENTER_X);
    wire signed [W-1:0] origin_y = pixel_center(first_y_2, CENTER_Y);

    reg signed [DELTA-1:0] dx_1 [0:2], dy_1 [0:2];
    reg signed [DELTA-1:0] dx_2 [0:2], dy_2 [0:2];
    reg signed [DELTA-1:0] dx_3 [0:2], dy_3 [0:2];
    reg signed [DELTA-1:0] dz1_1, dz2_1, dz1_2, dz2_2, dz1_3, dz2_3;
    reg signed [PRODUCT-1:0] depth_x1_4, depth_x2_4, depth_y1_4, depth_y2_4;

    always @(posedge clk) begin
        if (rst)
            valid_pipe <= 6'd0;
        else
            valid_pipe <= {valid_pipe[4:0], tri_valid};

        // Stage E0 -> E1: latch vertices, compute bounding box and depth deltas
        vertex[0] <= {tri_x0, tri_y0, tri_z0};
        vertex[1] <= {tri_x1, tri_y1, tri_z1};
        vertex[2] <= {tri_x2, tri_y2, tri_z2};
        tag       <= {tri_material, tri_attr};

        left_1   <= min_coord(min_coord(x[0], x[1]), x[2]);
        right_1  <= max_coord(max_coord(x[0], x[1]), x[2]);
        top_1    <= min_coord(min_coord(y[0], y[1]), y[2]);
        bottom_1 <= max_coord(max_coord(y[0], y[1]), y[2]);
        anchor_1 <= vertex[0];
        tag_1    <= tag;
        dz1_1    <= $signed(vertex[1][W-1:0]) - $signed(vertex[0][W-1:0]);
        dz2_1    <= $signed(vertex[2][W-1:0]) - $signed(vertex[0][W-1:0]);

        // Stage E2 -> E3: clip bounds and align with signed_area
        first_x_2 <= clipped_min_x;
        first_y_2 <= clipped_min_y;
        meta_2    <= {box_visible,
                      clipped_min_x, clip_pixel(raw_max_x, RENDER_WIDTH - 1),
                      clipped_min_y, clip_pixel(raw_max_y, RENDER_HEIGHT - 1),
                      tag_1, anchor_1};
        dz1_2 <= dz1_1;
        dz2_2 <= dz2_1;

        meta_3        <= meta_2;
        signed_area_3 <= signed_area;
        dz1_3         <= dz1_2;
        dz2_3         <= dz2_2;

        // Stage E4 -> E5: depth gradient products and final outputs
        meta_4     <= meta_3;
        area_4     <= -signed_area_3;
        front_4    <= signed_area_3[AREA-1];
        depth_x1_4 <= dz1_3 * dy_3[1];
        depth_x2_4 <= dz2_3 * dy_3[2];
        depth_y1_4 <= dz1_3 * dx_3[1];
        depth_y2_4 <= dz2_3 * dx_3[2];

        setup_visible <= box_visible_4 && front_4;
        {min_x, max_x, min_y, max_y, setup_material, setup_attr, depth_anchor} <= meta_4[META-2:0];
        area     <= area_4;
        depth_dx <= depth_x1_4 + depth_x2_4;
        depth_dy <= -(depth_y1_4 + depth_y2_4);
    end

    genvar i;
    generate
        for (i = 0; i < 3; i = i + 1) begin : g_edge
            localparam FIRST = (i + 1) % 3;
            localparam LAST  = (i + 2) % 3;

            reg signed [W-1:0]       start_x_1, start_y_1, start_x_2, start_y_2;
            reg signed [DELTA-1:0]   offset_x_3, offset_y_3;
            reg signed [PRODUCT-1:0] x_product_4, y_product_4;
            reg signed [AREA-1:0]    origin_5;
            reg signed [STEP-1:0]    step_x_4, step_y_4, step_x_5, step_y_5;
            reg                      inclusive_4, inclusive_5;

            assign {x[i], y[i]} = vertex[i][VERTEX-1:W];
            assign edge_origin[i*AREA +: AREA] = origin_5;
            assign edge_step_x[i*STEP +: STEP] = step_x_5;
            assign edge_step_y[i*STEP +: STEP] = step_y_5;
            assign edge_inclusive[i]           = inclusive_5;

            always @(posedge clk) begin
                start_x_1 <= x[FIRST];
                start_y_1 <= y[FIRST];
                dx_1[i]   <= x[LAST] - x[FIRST];
                dy_1[i]   <= y[LAST] - y[FIRST];

                start_x_2  <= start_x_1;
                start_y_2  <= start_y_1;
                dx_2[i]    <= dx_1[i];
                dy_2[i]    <= dy_1[i];

                offset_x_3 <= origin_x - start_x_2;
                offset_y_3 <= origin_y - start_y_2;
                dx_3[i]    <= dx_2[i];
                dy_3[i]    <= dy_2[i];

                x_product_4 <= offset_x_3 * dy_3[i];
                y_product_4 <= offset_y_3 * dx_3[i];
                step_x_4    <= {dy_3[i], {FRAC{1'b0}}};
                step_y_4    <= -$signed({dx_3[i], {FRAC{1'b0}}});
                inclusive_4 <= (dy_3[i] > 0) || (dy_3[i] == 0 && dx_3[i] < 0);

                origin_5    <= x_product_4 - y_product_4;
                step_x_5    <= step_x_4;
                step_y_5    <= step_y_4;
                inclusive_5 <= inclusive_4;
            end
        end
    endgenerate
endmodule
