`timescale 1ns/1ps
`include "rf_defs.vh"

// Parameterized scanline span rasterizer with exact floor-division depth stepping.
// Uses 10-step parallel binary search across the 3 edge equations to find the
// exact horizontal span clipped to [CLIP_MIN_X, CLIP_MAX_X], then runs dual
// parallel integer dividers for exact per-pixel depth interpolation.
module rf_scanline_raster #(
    parameter integer RENDER_WIDTH  = 640,
    parameter integer RENDER_HEIGHT = 480,
    parameter integer CLIP_MIN_X    = 0,
    parameter integer CLIP_MAX_X    = 639
) (
    input  wire clk,
    input  wire rst,
    input  wire cancel,
    input  wire request_valid,
    output wire request_ready,
    input  wire [9:0] line_y,
    input  wire setup_visible,
    input  wire [9:0] min_x, max_x, min_y, max_y,
    input  wire [3*`RF_AREA_WIDTH-1:0]      edge_origin,
    input  wire [3*`RF_EDGE_STEP_WIDTH-1:0] edge_step_x, edge_step_y,
    input  wire [2:0]                       edge_inclusive,
    input  wire [`RF_AREA_WIDTH-1:0]        area,
    input  wire [3*`RF_COORD_WIDTH-1:0]     depth_anchor,
    input  wire signed [`RF_AREA_WIDTH-1:0] depth_dx, depth_dy,
    input  wire [`RF_MAT_WIDTH-1:0]         setup_material,
    input  wire [`RF_ATTR_WIDTH-1:0]        setup_attr,

    output wire fragment_valid,
    input  wire fragment_ready,
    output reg  [9:0] fragment_x, fragment_y,
    output reg  signed [`RF_COORD_WIDTH-1:0] fragment_depth,
    output reg  [`RF_MAT_WIDTH-1:0]          fragment_material,
    output reg  [`RF_ATTR_WIDTH-1:0]         fragment_attr,
    output reg  raster_done
);
    localparam integer CENTER_X = RENDER_WIDTH / 2;
    localparam integer CENTER_Y = RENDER_HEIGHT / 2;

    localparam W    = `RF_COORD_WIDTH;
    localparam FRAC = `RF_COORD_FRAC;
    localparam A    = `RF_AREA_WIDTH;
    localparam S    = `RF_EDGE_STEP_WIDTH;
    localparam N    = A + W + 3;

    localparam [4:0]
        S_IDLE           = 5'd0,
        S_LINE_PRODUCTS  = 5'd1,
        S_LINE_EDGES     = 5'd2,
        S_SEARCH_INIT    = 5'd3,
        S_SEARCH         = 5'd4,
        S_BOUNDS         = 5'd5,
        S_BOUNDS_X       = 5'd6,
        S_BOUNDS_CLIP    = 5'd7,
        S_DEPTH_OFFSETS  = 5'd8,
        S_DEPTH_PRODUCTS = 5'd9,
        S_DEPTH_SUM      = 5'd10,
        S_DEPTH_ANCHOR   = 5'd11,
        S_DIV_LOAD       = 5'd12,
        S_DIVIDE         = 5'd13,
        S_DIV_RESULT     = 5'd14,
        S_EMIT           = 5'd15,
        S_FINISH         = 5'd16;

    reg [4:0] state;
    reg [9:0] first_x, last_x, line_offset, span_end;
    reg [3:0] search_bit;
    reg [A-1:0] denominator;
    reg [3*W-1:0] anchor;
    reg signed [A-1:0] gradient_x, gradient_y;

    assign request_ready  = !rst && !cancel && (state == S_IDLE);
    assign fragment_valid = !rst && !cancel && (state == S_EMIT);

    wire request_in_range = setup_visible && (area != 0) && !area[A-1] &&
                            (max_x >= CLIP_MIN_X) && (min_x <= CLIP_MAX_X) &&
                            (min_x <= max_x) && (max_x < RENDER_WIDTH) &&
                            (min_y <= line_y) && (line_y <= max_y) && (max_y < RENDER_HEIGHT);

    function inside_edge;
        input signed [A-1:0] value;
        input inclusive;
        begin
            inside_edge = (value > 0) || ((value == 0) && inclusive);
        end
    endfunction

    function signed [W-1:0] sample_coord;
        input [9:0] pixel;
        input integer center;
        begin
            sample_coord = (($signed({1'b0, pixel}) - center) <<< FRAC) + (1 << (FRAC - 1));
        end
    endfunction

    wire [10:0] left_bound [0:2], right_bound [0:2];
    wire [2:0]  reject_edge;
    wire [10:0] left01     = (left_bound[0] > left_bound[1]) ? left_bound[0] : left_bound[1];
    wire [10:0] span_left  = (left01 > left_bound[2]) ? left01 : left_bound[2];
    wire [10:0] right01    = (right_bound[0] < right_bound[1]) ? right_bound[0] : right_bound[1];
    wire [10:0] right012   = (right01 < right_bound[2]) ? right01 : right_bound[2];
    wire [10:0] box_width  = {1'b0, last_x} - {1'b0, first_x};
    wire [10:0] span_right = (right012 < box_width) ? right012 : box_width;

    reg [10:0] span_left_q, span_right_q, unclipped_left, unclipped_right;
    reg        empty_span;
    wire [10:0] clipped_left  = (unclipped_left < CLIP_MIN_X)  ? CLIP_MIN_X[10:0] : unclipped_left;
    wire [10:0] clipped_right = (unclipped_right > CLIP_MAX_X) ? CLIP_MAX_X[10:0] : unclipped_right;

    genvar ei;
    generate
        for (ei = 0; ei < 3; ei = ei + 1) begin : g_edge
            reg signed [A-1:0] origin, line_product, line_value;
            reg signed [S-1:0] step_x, step_y;
            reg inclusive, search_left, search_right;
            reg [9:0] search_position;
            reg signed [A-1:0] search_value, shifted_step;

            wire signed [A-1:0] trial_value = search_value + shifted_step;
            wire trial_inside = inside_edge(trial_value, inclusive);
            wire keep_trial   = (search_left && !trial_inside) || (search_right && trial_inside);

            assign reject_edge[ei] = (step_x <= 0) && !inside_edge(line_value, inclusive);
            assign left_bound[ei]  = search_left  ? ({1'b0, search_position} + 11'd1) : 11'd0;
            assign right_bound[ei] = search_right ? {1'b0, search_position}           : 11'd1023;

            always @(posedge clk) begin
                if (request_valid && request_ready) begin
                    origin    <= edge_origin[ei*A +: A];
                    step_x    <= edge_step_x[ei*S +: S];
                    step_y    <= edge_step_y[ei*S +: S];
                    inclusive <= edge_inclusive[ei];
                end
                case (state)
                    S_LINE_PRODUCTS: line_product <= step_y * $signed({1'b0, line_offset});
                    S_LINE_EDGES:    line_value   <= origin + line_product;
                    S_SEARCH_INIT: begin
                        search_position <= 10'd0;
                        search_value    <= line_value;
                        search_left     <= (step_x > 0) && !inside_edge(line_value, inclusive);
                        search_right    <= (step_x < 0) && inside_edge(line_value, inclusive);
                        shifted_step    <= $signed(step_x) <<< 9;
                    end
                    S_SEARCH: begin
                        if (keep_trial) begin
                            search_position <= search_position | (10'd1 << search_bit);
                            search_value    <= trial_value;
                        end
                        shifted_step <= shifted_step >>> 1;
                    end
                    default: begin end
                endcase
            end
        end
    endgenerate

    reg signed [W:0]   offset_x, offset_y;
    reg signed [N-1:0] x_product, y_product, anchor_product, depth_sum, numerator;
    reg signed [N-1:0] step_numerator;
    wire signed [W-1:0] sample_x = sample_coord(fragment_x, CENTER_X);
    wire signed [W-1:0] sample_y = sample_coord(fragment_y, CENTER_Y);

    reg [N-1:0] dividend  [0:1];
    reg [A-1:0] remainder [0:1];
    reg [1:0]   negative;
    reg [$clog2(N)-1:0] divide_bit;
    reg [A-1:0] depth_remainder, step_remainder;
    reg [W-1:0] depth_step;

    wire [A:0] remainder_sum   = {1'b0, depth_remainder} + {1'b0, step_remainder};
    wire       remainder_carry = (remainder_sum >= {1'b0, denominator});

    genvar di;
    generate
        for (di = 0; di < 2; di = di + 1) begin : g_divider
            wire [A:0] trial_rem    = {remainder[di], dividend[di][N-1]};
            wire       quotient_bit = (trial_rem >= {1'b0, denominator});

            always @(posedge clk) begin
                if (state == S_DIV_LOAD) begin
                    if (di == 0) begin
                        dividend[di] <= numerator[N-1] ? -numerator : numerator;
                        negative[di] <= numerator[N-1];
                    end else begin
                        dividend[di] <= step_numerator[N-1] ? -step_numerator : step_numerator;
                        negative[di] <= step_numerator[N-1];
                    end
                    remainder[di] <= {A{1'b0}};
                end else if (state == S_DIVIDE) begin
                    dividend[di]  <= {dividend[di][N-2:0], quotient_bit};
                    remainder[di] <= quotient_bit ? (trial_rem - denominator) : trial_rem[A-1:0];
                end
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (rst || cancel) begin
            state             <= S_IDLE;
            raster_done       <= 1'b0;
            fragment_x        <= 10'd0;
            fragment_y        <= 10'd0;
            fragment_depth    <= 0;
            fragment_material <= 0;
            fragment_attr     <= 0;
        end else begin
            raster_done <= 1'b0;
            case (state)
                S_IDLE: if (request_valid) begin
                    first_x           <= min_x;
                    last_x            <= max_x;
                    line_offset       <= line_y - min_y;
                    fragment_y        <= line_y;
                    fragment_material <= setup_material;
                    fragment_attr     <= setup_attr;
                    denominator       <= area;
                    anchor            <= depth_anchor;
                    gradient_x        <= depth_dx;
                    gradient_y        <= depth_dy;
                    state             <= request_in_range ? S_LINE_PRODUCTS : S_FINISH;
                end

                S_LINE_PRODUCTS: state <= S_LINE_EDGES;
                S_LINE_EDGES:    state <= S_SEARCH_INIT;

                S_SEARCH_INIT: begin
                    search_bit <= 4'd9;
                    state      <= (|reject_edge) ? S_FINISH : S_SEARCH;
                end

                S_SEARCH: begin
                    search_bit <= search_bit - 4'd1;
                    if (search_bit == 4'd0)
                        state <= S_BOUNDS;
                end

                S_BOUNDS: begin
                    span_left_q  <= span_left;
                    span_right_q <= span_right;
                    state        <= S_BOUNDS_X;
                end

                S_BOUNDS_X: begin
                    unclipped_left  <= {1'b0, first_x} + span_left_q;
                    unclipped_right <= {1'b0, first_x} + span_right_q;
                    empty_span      <= (span_left_q > span_right_q);
                    state           <= S_BOUNDS_CLIP;
                end

                S_BOUNDS_CLIP: begin
                    fragment_x <= clipped_left[9:0];
                    span_end   <= clipped_right[9:0];
                    state      <= (!empty_span && clipped_left <= clipped_right) ? S_DEPTH_OFFSETS : S_FINISH;
                end

                S_DEPTH_OFFSETS: begin
                    offset_x <= sample_x - $signed(anchor[3*W-1:2*W]);
                    offset_y <= sample_y - $signed(anchor[2*W-1:W]);
                    state    <= S_DEPTH_PRODUCTS;
                end

                S_DEPTH_PRODUCTS: begin
                    x_product      <= gradient_x * offset_x;
                    y_product      <= gradient_y * offset_y;
                    anchor_product <= $signed(anchor[W-1:0]) * $signed({1'b0, denominator});
                    step_numerator <= $signed(gradient_x) <<< FRAC;
                    state          <= S_DEPTH_SUM;
                end

                S_DEPTH_SUM: begin
                    depth_sum <= x_product + y_product;
                    state     <= S_DEPTH_ANCHOR;
                end

                S_DEPTH_ANCHOR: begin
                    numerator <= depth_sum + anchor_product;
                    state     <= S_DIV_LOAD;
                end

                S_DIV_LOAD: begin
                    divide_bit <= N - 1;
                    state      <= S_DIVIDE;
                end

                S_DIVIDE: begin
                    divide_bit <= divide_bit - 1'b1;
                    if (divide_bit == 0)
                        state <= S_DIV_RESULT;
                end

                S_DIV_RESULT: begin
                    fragment_depth  <= negative[0] ? (-dividend[0][W-1:0] - (remainder[0] != 0)) : dividend[0][W-1:0];
                    depth_step      <= negative[1] ? (-dividend[1][W-1:0] - (remainder[1] != 0)) : dividend[1][W-1:0];
                    depth_remainder <= (negative[0] && remainder[0] != 0) ? (denominator - remainder[0]) : remainder[0];
                    step_remainder  <= (negative[1] && remainder[1] != 0) ? (denominator - remainder[1]) : remainder[1];
                    state           <= S_EMIT;
                end

                S_EMIT: if (fragment_ready) begin
                    if (fragment_x == span_end) begin
                        raster_done <= 1'b1;
                        state       <= S_IDLE;
                    end else begin
                        fragment_x      <= fragment_x + 10'd1;
                        fragment_depth  <= fragment_depth + depth_step + remainder_carry;
                        depth_remainder <= remainder_carry ? (remainder_sum - denominator) : remainder_sum[A-1:0];
                    end
                end

                S_FINISH: begin
                    raster_done <= 1'b1;
                    state       <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
