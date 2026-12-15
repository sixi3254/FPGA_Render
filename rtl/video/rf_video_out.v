`timescale 1ns/1ps
`include "rf_defs.vh"

// Built-in 4-stage pipelined video test pattern generator (8 SMPTE-style color bars
// + lower-half calibration grid) aligned to PIPE_DELAY = 4.
module rf_video_test_pattern #(
    parameter integer H_ACTIVE    = 1280,
    parameter integer V_ACTIVE    = 1024,
    parameter integer COLOR_WIDTH = `RF_COLOR_RGB444
) (
    input  wire                   pixel_clk,
    input  wire [11:0]            x,
    input  wire [11:0]            y,
    output reg  [COLOR_WIDTH-1:0] pattern_color
);
    localparam integer BAR_W = H_ACTIVE / 8;

    function [COLOR_WIDTH-1:0] expand_rgb444;
        input [11:0] c12;
        reg [3:0] r4, g4, b4;
        begin
            r4 = c12[11:8];
            g4 = c12[7:4];
            b4 = c12[3:0];
            if (COLOR_WIDTH == 24)
                expand_rgb444 = {r4, r4, g4, g4, b4, b4};
            else if (COLOR_WIDTH == 16)
                expand_rgb444 = {r4, r4[3], g4, g4[3:2], b4, b4[3]};
            else
                expand_rgb444 = c12[COLOR_WIDTH-1:0];
        end
    endfunction

    reg [2:0] bar;
    reg       grid;
    reg [COLOR_WIDTH-1:0] c_s2, c_s3;

    always @(posedge pixel_clk) begin
        // Stage 1: bar index and grid mask
        bar <= (x < 1 * BAR_W) ? 3'd7 :
               (x < 2 * BAR_W) ? 3'd6 :
               (x < 3 * BAR_W) ? 3'd5 :
               (x < 4 * BAR_W) ? 3'd4 :
               (x < 5 * BAR_W) ? 3'd3 :
               (x < 6 * BAR_W) ? 3'd2 :
               (x < 7 * BAR_W) ? 3'd1 : 3'd0;
        grid <= (y >= (V_ACTIVE / 2)) &&
                (x[5:0] == 6'd0 || y[5:0] == 6'd0 ||
                 x == (H_ACTIVE - 1) || y == (V_ACTIVE - 1));

        // Stage 2: RGB expansion
        c_s2 <= expand_rgb444(grid ? 12'h888 : {{4{bar[2]}}, {4{bar[1]}}, {4{bar[0]}}});

        // Stage 3 & 4: match 4-cycle scanout bridge latency
        c_s3          <= c_s2;
        pattern_color <= c_s3;
    end
endmodule
