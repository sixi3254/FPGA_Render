`timescale 1ns/1ps

// Async-assertion, 2-stage synchronous-release reset synchronizer.
// Safe for Xilinx 7-Series INIT state and Vivado CDC analysis.
module rf_reset_sync #(
    parameter ACTIVE_LOW = 1
) (
    input  wire clk,
    input  wire async_rst,
    output wire rst
);
    wire rst_active = ACTIVE_LOW ? !async_rst : async_rst;

    (* ASYNC_REG = "TRUE" *) reg [1:0] sync_pipe = 2'b11;

    always @(posedge clk or posedge rst_active) begin
        if (rst_active)
            sync_pipe <= 2'b11;
        else
            sync_pipe <= {sync_pipe[0], 1'b0};
    end

    assign rst = sync_pipe[1];
endmodule
