`timescale 1ns/1ps
`include "rf_defs.vh"

// Pluggable pixel post-processing stage:
//   1. Per-channel brightness/exposure gain scaling (5-bit gain, 16 = 1.0x, saturated).
//   2. Optional octagonal radial vignette / fog mask centered at (focus_x, focus_y)
//      (generalized from FPGA_Motion_System's maze_fog).
// Supports RGB444 (12b), RGB565 (16b), and RGB888 (24b).
module rf_post_process #(
    parameter integer COLOR_WIDTH     = `RF_COLOR_RGB444,
    parameter integer ENABLE_VIGNETTE = 1,
    parameter integer CLEAR_RADIUS    = 80,
    parameter integer FADE_STEP       = 16,
    parameter [COLOR_WIDTH-1:0] FOG_COLOR = {COLOR_WIDTH{1'b0}}
) (
    input  wire                   clk,
    input  wire                   rst,
    input  wire                   in_valid,
    input  wire [9:0]             pixel_x,
    input  wire [9:0]             pixel_y,
    input  wire [COLOR_WIDTH-1:0] color_in,
    input  wire [4:0]             display_gain,
    input  wire                   vignette_enable,
    input  wire [9:0]             focus_x,
    input  wire [9:0]             focus_y,
    output reg                    out_valid,
    output reg  [COLOR_WIDTH-1:0] color_out
);
    // Per-channel gain scaling (gain / 16 with saturation)
    function [7:0] scale_ch8;
        input [7:0] ch;
        input [4:0] gain;
        reg [12:0] prod;
        begin
            prod = ch * gain;
            scale_ch8 = (prod[12:4] > 9'd255) ? 8'd255 : prod[11:4];
        end
    endfunction

    function [5:0] scale_ch6;
        input [5:0] ch;
        input [4:0] gain;
        reg [10:0] prod;
        begin
            prod = ch * gain;
            scale_ch6 = (prod[10:4] > 7'd63) ? 6'd63 : prod[9:4];
        end
    endfunction

    function [4:0] scale_ch5;
        input [4:0] ch;
        input [4:0] gain;
        reg [9:0] prod;
        begin
            prod = ch * gain;
            scale_ch5 = (prod[9:4] > 6'd31) ? 5'd31 : prod[8:4];
        end
    endfunction

    function [3:0] scale_ch4;
        input [3:0] ch;
        input [4:0] gain;
        reg [8:0] prod;
        begin
            prod = ch * gain;
            scale_ch4 = (prod[8:4] > 5'd15) ? 4'd15 : prod[7:4];
        end
    endfunction

    function [COLOR_WIDTH-1:0] apply_gain;
        input [COLOR_WIDTH-1:0] c;
        input [4:0] gain;
        begin
            if (COLOR_WIDTH == 24)
                apply_gain = {scale_ch8(c[23:16], gain), scale_ch8(c[15:8], gain), scale_ch8(c[7:0], gain)};
            else if (COLOR_WIDTH == 16)
                apply_gain = {scale_ch5(c[15:11], gain), scale_ch6(c[10:5], gain), scale_ch5(c[4:0], gain)};
            else
                apply_gain = {scale_ch4(c[11:8], gain), scale_ch4(c[7:4], gain), scale_ch4(c[3:0], gain)};
        end
    endfunction

    function [COLOR_WIDTH-1:0] shift_color;
        input [COLOR_WIDTH-1:0] c;
        input [1:0] sh;
        begin
            if (COLOR_WIDTH == 24)
                shift_color = {c[23:16] >> sh, c[15:8] >> sh, c[7:0] >> sh};
            else if (COLOR_WIDTH == 16)
                shift_color = {c[15:11] >> sh, c[10:5] >> sh, c[4:0] >> sh};
            else
                shift_color = {c[11:8] >> sh, c[7:4] >> sh, c[3:0] >> sh};
        end
    endfunction

    wire [COLOR_WIDTH-1:0] gained_color = apply_gain(color_in, display_gain);

    // Octagonal Euclidean distance approximation: max(dx, dy) + min(dx, dy)/2
    wire [9:0] dx = (pixel_x >= focus_x) ? (pixel_x - focus_x) : (focus_x - pixel_x);
    wire [9:0] dy = (pixel_y >= focus_y) ? (pixel_y - focus_y) : (focus_y - pixel_y);
    wire [9:0] dmax = (dx >= dy) ? dx : dy;
    wire [9:0] dmin = (dx >= dy) ? dy : dx;
    wire [10:0] oct_dist = {1'b0, dmax} + {2'b00, dmin[9:1]};

    wire [COLOR_WIDTH-1:0] vig_color =
        (oct_dist <= CLEAR_RADIUS)                  ? gained_color :
        (oct_dist <= CLEAR_RADIUS + FADE_STEP)      ? shift_color(gained_color, 2'd1) :
        (oct_dist <= CLEAR_RADIUS + 2 * FADE_STEP)  ? shift_color(gained_color, 2'd2) :
                                                      FOG_COLOR;

    always @(posedge clk) begin
        if (rst) begin
            out_valid <= 1'b0;
            color_out <= {COLOR_WIDTH{1'b0}};
        end else begin
            out_valid <= in_valid;
            if (!in_valid)
                color_out <= {COLOR_WIDTH{1'b0}};
            else if (ENABLE_VIGNETTE && vignette_enable)
                color_out <= vig_color;
            else
                color_out <= gained_color;
        end
    end
endmodule
