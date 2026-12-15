`timescale 1ns/1ps
`include "rf_defs.vh"

// Parameterized AMD/Xilinx 7-Series MMCME2_BASE + BUFG pixel clock synthesizer.
// Works across Artix-7, Spartan-7, Kintex-7, and Zynq-7000 devices.
//
// Either select a standard VIDEO_MODE with a 100 MHz input clock (automatic
// VCO-compliant parameters in [600, 1200] MHz), or set CUSTOM_MMCM=1 and
// supply CLKIN_PERIOD_NS, DIVCLK_DIVIDE, CLKFBOUT_MULT_F, CLKOUT0_DIVIDE_F
// for any board oscillator frequency (e.g., 50 MHz, 125 MHz, 200 MHz).
module rf_clock_7series #(
    parameter VIDEO_MODE       = `RF_VIDEO_SXGA_1280X1024,
    parameter CUSTOM_MMCM      = 0,
    parameter real CLKIN_PERIOD_NS  = 10.0,
    parameter integer DIVCLK_DIVIDE = 5,
    parameter real CLKFBOUT_MULT_F  = 54.0,
    parameter real CLKOUT0_DIVIDE_F = 10.0,
    parameter SIM_BYPASS_MMCM  = 0
) (
    input  wire sys_clk,
    input  wire sys_rst,
    output wire pixel_clk,
    output wire pixel_rst,
    output wire render_rst,
    output wire mmcm_locked
);
    // Resolve preset MMCM parameters for a 100 MHz input clock (VCO in 600..1200 MHz)
    localparam integer EFF_DIV = CUSTOM_MMCM ? DIVCLK_DIVIDE :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)    ? 1 :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600)   ? 1 :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768)   ? 2 :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)    ? 4 : 5;

    localparam real EFF_MULT = CUSTOM_MMCM ? CLKFBOUT_MULT_F :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)    ? 10.0   :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600)   ? 10.0   :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768)   ? 19.5   :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)    ? 37.125 : 54.0;

    localparam real EFF_OUT0 = CUSTOM_MMCM ? CLKOUT0_DIVIDE_F :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)    ? 40.0 :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600)   ? 25.0 :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768)   ? 15.0 :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)    ? 12.5 : 10.0;

    wire locked_int;

    generate
`ifndef SYNTHESIS
        if (SIM_BYPASS_MMCM) begin : g_sim_clk
            // Behavioral MMCM substitute for fast simulation without UNISIM.
            localparam real OUT_PERIOD_NS = (CLKIN_PERIOD_NS * EFF_DIV * EFF_OUT0) / EFF_MULT;
            localparam real HALF_PERIOD_NS = OUT_PERIOD_NS / 2.0;
            reg sim_pclk = 1'b0;
            reg [3:0] lock_cnt = 4'd0;
            reg sim_locked = 1'b0;

            always #(HALF_PERIOD_NS) sim_pclk = ~sim_pclk;

            always @(posedge sys_clk or posedge sys_rst) begin
                if (sys_rst) begin
                    lock_cnt   <= 4'd0;
                    sim_locked <= 1'b0;
                end else if (!sim_locked) begin
                    if (lock_cnt == 4'd15)
                        sim_locked <= 1'b1;
                    else
                        lock_cnt <= lock_cnt + 4'd1;
                end
            end

            assign pixel_clk  = sim_pclk;
            assign locked_int = sim_locked;
        end else
`endif
        begin : g_mmcm_7series
            wire feedback_raw, feedback_buf, pixel_raw;

            MMCME2_BASE #(
                .BANDWIDTH("OPTIMIZED"),
                .CLKIN1_PERIOD(CLKIN_PERIOD_NS),
                .DIVCLK_DIVIDE(EFF_DIV),
                .CLKFBOUT_MULT_F(EFF_MULT),
                .CLKOUT0_DIVIDE_F(EFF_OUT0),
                .STARTUP_WAIT("FALSE")
            ) u_mmcm (
                .CLKIN1(sys_clk),
                .RST(sys_rst),
                .PWRDWN(1'b0),
                .CLKFBIN(feedback_buf),
                .CLKFBOUT(feedback_raw),
                .CLKOUT0(pixel_raw),
                .LOCKED(locked_int)
            );

            BUFG u_fb_buf (.I(feedback_raw), .O(feedback_buf));
            BUFG u_px_buf (.I(pixel_raw),    .O(pixel_clk));
        end
    endgenerate

    assign mmcm_locked = locked_int;

    wire domain_rst_n = locked_int && !sys_rst;
    rf_reset_sync #(.ACTIVE_LOW(1)) u_pixel_rst (
        .clk(pixel_clk), .async_rst(domain_rst_n), .rst(pixel_rst)
    );
    rf_reset_sync #(.ACTIVE_LOW(1)) u_render_rst (
        .clk(sys_clk), .async_rst(domain_rst_n), .rst(render_rst)
    );
endmodule
