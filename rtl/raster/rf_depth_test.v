`timescale 1ns/1ps
`include "rf_defs.vh"

// Configurable signed Z-buffer comparison unit supporting arbitrary color widths.
module rf_depth_test #(
    parameter integer COLOR_WIDTH = `RF_COLOR_RGB444,
    parameter integer DEPTH_MODE  = `RF_DEPTH_LESS
) (
    input  wire signed [`RF_COORD_WIDTH-1:0] candidate_depth,
    input  wire signed [`RF_COORD_WIDTH-1:0] stored_depth,
    input  wire [COLOR_WIDTH-1:0]            candidate_color,
    input  wire [COLOR_WIDTH-1:0]            stored_color,
    input  wire                              candidate_valid,
    input  wire                              stored_valid,
    output wire                              write_enable,
    output wire signed [`RF_COORD_WIDTH-1:0] result_depth,
    output wire [COLOR_WIDTH-1:0]            result_color
);
    wire depth_pass = (DEPTH_MODE == `RF_DEPTH_ALWAYS) ? 1'b1 :
                      (DEPTH_MODE == `RF_DEPTH_LEQUAL) ? (candidate_depth <= stored_depth) :
                                                         (candidate_depth <  stored_depth);

    assign write_enable = candidate_valid && (!stored_valid || depth_pass);
    assign result_depth = write_enable ? candidate_depth : stored_depth;
    assign result_color = write_enable ? candidate_color : stored_color;
endmodule
