`timescale 1ns/1ps
`include "rf_defs.vh"

// Parameterized 3x3 fixed-point affine transform: out = clamp((M * in) >>> 16 + T).
// Row-major matrix M (signed Q2.16, 18-bit, aligned to 7-Series DSP48E1 B-port).
// Coordinates and translation T are signed Q10.10 (20-bit, aligned to DSP48E1 A-port).
// PIPELINED=1 uses 3 clock cycles; PIPELINED=0 is purely combinational.
module rf_mat3_mul #(
    parameter PIPELINED = 1
) (
    input  wire clk,
    input  wire signed [`RF_COORD_WIDTH-1:0] in_x, in_y, in_z,
    input  wire [9*`RF_COEFF_WIDTH-1:0]      matrix,
    input  wire signed [`RF_COORD_WIDTH-1:0] tx, ty, tz,
    output wire signed [`RF_COORD_WIDTH-1:0] out_x, out_y, out_z
);
    localparam CW = `RF_COORD_WIDTH;
    localparam MW = `RF_COEFF_WIDTH;
    localparam MF = `RF_COEFF_FRAC;
    localparam PW = `RF_PRODUCT_WIDTH;
    localparam AW = `RF_ACCUM_WIDTH;

    localparam signed [AW-1:0] ONE       = 1;
    localparam signed [AW-1:0] MIN_COORD = -(ONE <<< (CW - 1));
    localparam signed [AW-1:0] MAX_COORD = -MIN_COORD - ONE;

    function signed [CW-1:0] clamp_coord;
        input signed [AW-1:0] val;
        begin
            if (val > MAX_COORD)
                clamp_coord = MAX_COORD[CW-1:0];
            else if (val < MIN_COORD)
                clamp_coord = MIN_COORD[CW-1:0];
            else
                clamp_coord = val[CW-1:0];
        end
    endfunction

    wire signed [CW-1:0] trans [0:2];
    assign trans[0] = tx;
    assign trans[1] = ty;
    assign trans[2] = tz;

    wire signed [CW-1:0] res [0:2];
    assign out_x = res[0];
    assign out_y = res[1];
    assign out_z = res[2];

    genvar i;
    generate
        for (i = 0; i < 3; i = i + 1) begin : g_row
            wire signed [MW-1:0] m0 = matrix[(9 - 3*i)*MW - 1 -: MW];
            wire signed [MW-1:0] m1 = matrix[(8 - 3*i)*MW - 1 -: MW];
            wire signed [MW-1:0] m2 = matrix[(7 - 3*i)*MW - 1 -: MW];

            if (PIPELINED) begin : g_pipe
                reg signed [PW-1:0] p0, p1, p2;
                reg signed [AW-1:0] sum01, p2_d1, total;
                reg signed [CW-1:0] t_d1, t_d2, t_d3;
                wire signed [AW-1:0] shifted = (total >>> MF) + t_d3;

                always @(posedge clk) begin
                    // Stage 1: DSP48E1 products
                    p0   <= in_x * m0;
                    p1   <= in_y * m1;
                    p2   <= in_z * m2;
                    t_d1 <= trans[i];
                    // Stage 2: partial sum
                    sum01 <= $signed(p0) + $signed(p1);
                    p2_d1 <= p2;
                    t_d2  <= t_d1;
                    // Stage 3: final accumulation
                    total <= sum01 + p2_d1;
                    t_d3  <= t_d2;
                end

                assign res[i] = clamp_coord(shifted);
            end else begin : g_comb
                wire signed [AW-1:0] p0 = in_x * m0;
                wire signed [AW-1:0] p1 = in_y * m1;
                wire signed [AW-1:0] p2 = in_z * m2;
                wire signed [AW-1:0] shifted = ((p0 + p1 + p2) >>> MF) + trans[i];
                assign res[i] = clamp_coord(shifted);
            end
        end
    endgenerate
endmodule
