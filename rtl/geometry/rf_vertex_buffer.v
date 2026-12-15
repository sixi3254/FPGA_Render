`timescale 1ns/1ps
`include "rf_defs.vh"

// Double-buffered projected vertex cache with 3 simultaneous read ports.
// REGISTERED_READ=1 infers three parallel 7-Series Block RAMs (RAMB18/RAMB36).
module rf_vertex_buffer #(
    parameter ADDRESS_BITS    = 10,
    parameter REGISTERED_READ = 1
) (
    input  wire clk,
    input  wire rst,
    input  wire publish,
    input  wire write_enable,
    input  wire [ADDRESS_BITS-1:0] write_index,
    input  wire [3*`RF_COORD_WIDTH-1:0] write_vertex,
    input  wire [ADDRESS_BITS-1:0] index0, index1, index2,
    output wire [3*`RF_COORD_WIDTH-1:0] vertex0, vertex1, vertex2,
    output reg  scene_ready
);
    localparam VW = 3 * `RF_COORD_WIDTH;
    localparam DEPTH = (2 << ADDRESS_BITS);

    reg active_bank;
    wire write_bank = ~active_bank;

    wire [ADDRESS_BITS-1:0] raddr [0:2];
    wire [VW-1:0] rdata [0:2];
    assign raddr[0] = index0;
    assign raddr[1] = index1;
    assign raddr[2] = index2;
    assign vertex0  = rdata[0];
    assign vertex1  = rdata[1];
    assign vertex2  = rdata[2];

    genvar i;
    generate
        if (REGISTERED_READ) begin : g_bram
            for (i = 0; i < 3; i = i + 1) begin : g_port
                (* ram_style = "block" *) reg [VW-1:0] mem [0:DEPTH-1];
                reg [VW-1:0] q;
                assign rdata[i] = q;

                always @(posedge clk) begin
                    if (!rst && write_enable)
                        mem[{write_bank, write_index}] <= write_vertex;
                    q <= mem[{active_bank, raddr[i]}];
                end
            end
        end else begin : g_async
            reg [VW-1:0] mem [0:DEPTH-1];
            assign rdata[0] = mem[{active_bank, raddr[0]}];
            assign rdata[1] = mem[{active_bank, raddr[1]}];
            assign rdata[2] = mem[{active_bank, raddr[2]}];

            always @(posedge clk) begin
                if (!rst && write_enable)
                    mem[{write_bank, write_index}] <= write_vertex;
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (rst) begin
            scene_ready <= 1'b0;
            active_bank <= 1'b0;
        end else if (publish) begin
            active_bank <= ~active_bank;
            scene_ready <= 1'b1;
        end
    end
endmodule
