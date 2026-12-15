`timescale 1ns/1ps
`include "rf_defs.vh"

// Parameterized weak-perspective / perspective projector.
// Computes scale = (SCALE_NUM / SCALE_DEN) * D / (D + camera_z) via a compact
// 16-cycle iterative divider, then maps camera_x/y to screen offsets (Q10.10).
// Guards against zero/negative denominator by clamping distance >= MIN_DISTANCE.
module rf_perspective_proj #(
    parameter integer CAMERA_DISTANCE = 2048,
    parameter integer SCALE_NUM       = 72,
    parameter integer SCALE_DEN       = 100,
    parameter integer INVERT_Y        = 1
) (
    input  wire clk,
    input  wire rst,
    input  wire start,
    input  wire signed [`RF_COORD_WIDTH-1:0] camera_x, camera_y, camera_z,
    output reg  busy,
    output reg  signed [`RF_COORD_WIDTH-1:0] screen_x, screen_y, depth,
    output reg  project_valid
);
    localparam CW         = `RF_COORD_WIDTH;
    localparam CF         = `RF_COORD_FRAC;
    localparam SCALE_BITS = `RF_COEFF_FRAC;
    localparam DIV_BITS   = `RF_ACCUM_WIDTH;

    localparam signed [DIV_BITS-1:0] CENTER_DISTANCE = CAMERA_DISTANCE << CF;
    localparam signed [DIV_BITS-1:0] MIN_DISTANCE    = 64 << CF;
    localparam [DIV_BITS-1:0] CENTER_SCALE =
        ((SCALE_NUM << SCALE_BITS) + (SCALE_DEN / 2)) / SCALE_DEN;
    localparam [DIV_BITS-1:0] NUMERATOR = CENTER_DISTANCE * CENTER_SCALE;

    reg signed [CW-1:0] x_hold, y_hold, z_hold;
    reg [DIV_BITS-1:0] remainder, shifted_divisor;
    reg [SCALE_BITS-1:0] quotient;
    reg [3:0] bit_index;
    reg scaling;

    wire signed [DIV_BITS-1:0] raw_dist = CENTER_DISTANCE + camera_z;
    wire [DIV_BITS-1:0] safe_dist = (raw_dist < MIN_DISTANCE) ? MIN_DISTANCE : raw_dist;
    wire quotient_bit = (remainder >= shifted_divisor);
    wire [SCALE_BITS-1:0] quotient_next = {quotient[SCALE_BITS-2:0], quotient_bit};
    wire signed [DIV_BITS-1:0] x_product = x_hold * $signed({1'b0, quotient});
    wire signed [DIV_BITS-1:0] y_product = y_hold * $signed({1'b0, quotient});

    always @(posedge clk) begin
        if (rst) begin
            busy          <= 1'b0;
            scaling       <= 1'b0;
            project_valid <= 1'b0;
            screen_x      <= 0;
            screen_y      <= 0;
            depth         <= 0;
        end else begin
            project_valid <= 1'b0;
            if (busy) begin
                if (scaling) begin
                    screen_x      <= x_product >>> SCALE_BITS;
                    screen_y      <= INVERT_Y ? ((-y_product) >>> SCALE_BITS)
                                              : (y_product >>> SCALE_BITS);
                    depth         <= z_hold;
                    busy          <= 1'b0;
                    scaling       <= 1'b0;
                    project_valid <= 1'b1;
                end else begin
                    if (quotient_bit)
                        remainder <= remainder - shifted_divisor;
                    shifted_divisor <= shifted_divisor >> 1;
                    quotient        <= quotient_next;
                    bit_index       <= bit_index - 1'b1;
                    scaling         <= (bit_index == 4'd0);
                end
            end else if (start) begin
                x_hold          <= camera_x;
                y_hold          <= camera_y;
                z_hold          <= camera_z;
                remainder       <= NUMERATOR;
                shifted_divisor <= safe_dist << (SCALE_BITS - 1);
                quotient        <= 0;
                bit_index       <= SCALE_BITS - 1;
                busy            <= 1'b1;
            end
        end
    end
endmodule
