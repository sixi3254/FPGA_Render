`timescale 1ns/1ps
`include "rf_defs.vh"

// Default pluggable material/attribute LUT fragment shader with 1-stage elastic pipeline.
// Preserves material families 0/1/2 from FPGA_Motion_System (board/wall/hole) and adds
// general-purpose 3D palettes (material 3..15) plus a procedural checkerboard (material 5).
// Automatically adapts output bit width to RGB444 (12b), RGB565 (16b), or RGB888 (24b).
module rf_shader_lut #(
    parameter integer COLOR_WIDTH = `RF_COLOR_RGB444,
    parameter [COLOR_WIDTH-1:0] DEFAULT_COLOR = {COLOR_WIDTH{1'b0}}
) (
    input  wire clk,
    input  wire rst,
    input  wire cancel,
    input  wire fragment_valid,
    output wire fragment_ready,
    input  wire [9:0]                        fragment_x, fragment_y,
    input  wire signed [`RF_COORD_WIDTH-1:0] fragment_depth,
    input  wire [`RF_MAT_WIDTH-1:0]          fragment_material,
    input  wire [`RF_ATTR_WIDTH-1:0]         fragment_attr,

    output wire shade_valid,
    input  wire shade_ready,
    output reg  [9:0]                        shade_x, shade_y,
    output reg  signed [`RF_COORD_WIDTH-1:0] shade_depth,
    output reg  [COLOR_WIDTH-1:0]            shade_color
);
    // Expand 12-bit RGB444 to target COLOR_WIDTH (12, 16, or 24)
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

    reg [11:0] base_rgb444;
    wire checker_alt = fragment_x[4] ^ fragment_y[4];

    always @* begin
        case (fragment_material)
            // Material 0: Wood/Board family (FPGA_Motion_System compatible)
            4'd0: case (fragment_attr)
                4'd0: base_rgb444 = 12'h754;
                4'd1: base_rgb444 = 12'h321;
                4'd2: base_rgb444 = 12'h532;
                4'd3: base_rgb444 = 12'hA75;
                4'd4: base_rgb444 = 12'h876;
                4'd5: base_rgb444 = 12'h432;
                4'd6: base_rgb444 = 12'hB86;
                4'd7: base_rgb444 = 12'h987;
                default: base_rgb444 = 12'h754;
            endcase

            // Material 1: Brass/Wall family (FPGA_Motion_System compatible)
            4'd1: case (fragment_attr)
                4'd0: base_rgb444 = 12'h754;
                4'd1: base_rgb444 = 12'hDA8;
                4'd2: base_rgb444 = 12'hB86;
                4'd3: base_rgb444 = 12'h532;
                4'd4: base_rgb444 = 12'h643;
                default: base_rgb444 = 12'hDA8;
            endcase

            // Material 2: Goal/Hole family (FPGA_Motion_System compatible)
            4'd2: case (fragment_attr)
                4'd0: base_rgb444 = 12'hB86;
                4'd1: base_rgb444 = 12'h310;
                4'd2: base_rgb444 = 12'h100;
                4'd3: base_rgb444 = 12'h5E4;
                4'd4: base_rgb444 = 12'hFC2;
                default: base_rgb444 = 12'h102;
            endcase

            // Material 3: General 3D Shaded Face Palette (16 vibrant faces)
            4'd3: case (fragment_attr)
                4'd0:  base_rgb444 = 12'hE44; // Crimson
                4'd1:  base_rgb444 = 12'h4D6; // Emerald
                4'd2:  base_rgb444 = 12'h48F; // Azure
                4'd3:  base_rgb444 = 12'hFC3; // Amber Gold
                4'd4:  base_rgb444 = 12'h3DE; // Cyan
                4'd5:  base_rgb444 = 12'hD5C; // Magenta
                4'd6:  base_rgb444 = 12'hF83; // Coral Orange
                4'd7:  base_rgb444 = 12'h6B9; // Sage Teal
                4'd8:  base_rgb444 = 12'hDDD; // Light Silver
                4'd9:  base_rgb444 = 12'h567; // Slate
                4'd10: base_rgb444 = 12'hA33; // Dark Red
                4'd11: base_rgb444 = 12'h284; // Forest Green
                4'd12: base_rgb444 = 12'h25A; // Deep Blue
                4'd13: base_rgb444 = 12'hB92; // Ochre
                4'd14: base_rgb444 = 12'h84D; // Violet
                default: base_rgb444 = 12'hFFF; // White
            endcase

            // Material 4: Cool Metallic Gradient (attr = intensity 0..15)
            4'd4: base_rgb444 = {fragment_attr[3:1], 1'b0,
                                 fragment_attr,
                                 (fragment_attr < 4'd14) ? (fragment_attr + 4'd2) : 4'd15};

            // Material 5: Procedural 16x16 Checkerboard Floor/Surface
            4'd5: base_rgb444 = checker_alt ? {fragment_attr, 4'h9, 4'h7}
                                            : {4'h3, fragment_attr, 4'h5};

            // Materials 6..15: Direct synthetic RGB444 mapping from {mat, attr}
            default: base_rgb444 = {fragment_material, fragment_attr, fragment_material ^ fragment_attr};
        endcase
    end

    reg occupied;
    assign fragment_ready = !rst && !cancel && (!occupied || shade_ready);
    assign shade_valid    = !rst && !cancel && occupied;

    always @(posedge clk) begin
        if (rst || cancel) begin
            occupied    <= 1'b0;
            shade_x     <= 10'd0;
            shade_y     <= 10'd0;
            shade_depth <= 0;
            shade_color <= DEFAULT_COLOR;
        end else if (fragment_ready) begin
            occupied <= fragment_valid;
            if (fragment_valid) begin
                shade_x     <= fragment_x;
                shade_y     <= fragment_y;
                shade_depth <= fragment_depth;
                shade_color <= expand_rgb444(base_rgb444);
            end
        end
    end
endmodule
