`timescale 1ns/1ps
`include "rf_defs.vh"

// Elastic ready/valid triangle stream with fenced tri_frame_done pulse.
module rf_tri_stream (
    input  wire clk,
    input  wire rst,
    input  wire offer_valid,
    output wire offer_ready,
    input  wire offer_last,
    input  wire offer_empty,
    input  wire [`RF_TRI_PAYLOAD_W-1:0] offer_payload,
    output reg  tri_valid,
    input  wire tri_ready,
    output reg  tri_frame_done,
    `RF_TRI_PAYLOAD_PORTS(output)
);
    reg [`RF_TRI_PAYLOAD_W-1:0] payload;
    reg last;

    assign {tri_x0, tri_y0, tri_z0,
            tri_x1, tri_y1, tri_z1,
            tri_x2, tri_y2, tri_z2,
            tri_material, tri_attr} = payload;

    assign offer_ready = !rst && !tri_frame_done && (!tri_valid || (tri_ready && !last));

    always @(posedge clk) begin
        if (rst) begin
            payload        <= {`RF_TRI_PAYLOAD_W{1'b0}};
            last           <= 1'b0;
            tri_valid      <= 1'b0;
            tri_frame_done <= 1'b0;
        end else begin
            tri_frame_done <= 1'b0;
            if (tri_valid && tri_ready) begin
                tri_valid      <= 1'b0;
                tri_frame_done <= last;
            end
            if (offer_valid && offer_ready) begin
                if (offer_empty) begin
                    tri_frame_done <= 1'b1;
                end else begin
                    payload   <= offer_payload;
                    last      <= offer_last;
                    tri_valid <= 1'b1;
                end
            end
        end
    end
endmodule
