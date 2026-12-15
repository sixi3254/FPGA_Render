`timescale 1ns/1ps
`include "rf_defs.vh"

// Configurable 2D screen-space triangle winding / backface culler.
// In Y-down screen coordinates, counterclockwise triangles have signed_area < 0.
// PIPELINED=1 produces signed_area and visible 2 clocks after inputs are sampled.
module rf_face_cull #(
    parameter PIPELINED = 1,
    parameter CULL_MODE = `RF_CULL_BACK_CCW
) (
    input  wire clk,
    input  wire signed [`RF_COORD_WIDTH-1:0] tri_x0, tri_y0,
    input  wire signed [`RF_COORD_WIDTH-1:0] tri_x1, tri_y1,
    input  wire signed [`RF_COORD_WIDTH-1:0] tri_x2, tri_y2,
    output wire visible,
    output wire signed [`RF_AREA_WIDTH-1:0] signed_area
);
    localparam DW = `RF_DELTA_WIDTH;
    localparam PW = 2 * DW;

    wire signed [DW-1:0] dx1 = tri_x1 - tri_x0;
    wire signed [DW-1:0] dy1 = tri_y1 - tri_y0;
    wire signed [DW-1:0] dx2 = tri_x2 - tri_x0;
    wire signed [DW-1:0] dy2 = tri_y2 - tri_y0;
    wire signed [PW-1:0] cross_a, cross_b;

    generate
        if (PIPELINED) begin : g_pipe
            reg signed [DW-1:0] dx1_q, dy1_q, dx2_q, dy2_q;
            reg signed [PW-1:0] cross_a_q, cross_b_q;

            always @(posedge clk) begin
                dx1_q     <= dx1;
                dy1_q     <= dy1;
                dx2_q     <= dx2;
                dy2_q     <= dy2;
                cross_a_q <= dx1_q * dy2_q;
                cross_b_q <= dy1_q * dx2_q;
            end

            assign cross_a = cross_a_q;
            assign cross_b = cross_b_q;
        end else begin : g_comb
            assign cross_a = dx1 * dy2;
            assign cross_b = dy1 * dx2;
        end
    endgenerate

    assign signed_area = cross_a - cross_b;
    assign visible = (CULL_MODE == `RF_CULL_BACK_CCW) ? (cross_a < cross_b) :
                     (CULL_MODE == `RF_CULL_FRONT_CW) ? (cross_a > cross_b) :
                                                        (cross_a != cross_b);
endmodule
