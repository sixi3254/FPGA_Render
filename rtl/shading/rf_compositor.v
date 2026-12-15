`timescale 1ns/1ps
`include "rf_defs.vh"

// Multi-layer pixel compositor: Background < 3D/2.5D Scene < 2D/UI Overlay.
// Clamps output to black during blanking or reset.
module rf_compositor #(
    parameter integer COLOR_WIDTH = `RF_COLOR_RGB444
) (
    input  wire                   rst,
    input  wire                   video_active,
    input  wire [COLOR_WIDTH-1:0] background_color,
    input  wire                   scene_valid,
    input  wire [COLOR_WIDTH-1:0] scene_color,
    input  wire                   overlay_valid,
    input  wire [COLOR_WIDTH-1:0] overlay_color,
    output wire [COLOR_WIDTH-1:0] render_color,
    output wire                   render_valid
);
    wire [COLOR_WIDTH-1:0] selected = overlay_valid ? overlay_color :
                                      scene_valid   ? scene_color   :
                                                      background_color;

    assign render_valid = !rst && video_active;
    assign render_color = render_valid ? selected : {COLOR_WIDTH{1'b0}};
endmodule
