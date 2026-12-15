`timescale 1ns/1ps
`include "rf_defs.vh"

// Testbench: Verifies asynchronous dual-clock CDC in rf_scanout_bridge + rf_video_timing.
// Drives render_clk = 100 MHz and pixel_clk = 108 MHz (non-integer ratio) with 2x2 scaling,
// checking every active pixel, blanking zero-clamp, and atomic metadata mailbox transfer.
module tb_rf_scanout_bridge;
    localparam integer RW = 64;
    localparam integer RH = 32;
    localparam integer DW = 128;
    localparam integer DH = 64;
    localparam integer H_TOT = 176;
    localparam integer V_TOT = 80;

    reg render_clk = 1'b0;
    always #5.0 render_clk = ~render_clk; // 100 MHz

    reg pixel_clk = 1'b0;
    always #4.6296 pixel_clk = ~pixel_clk; // ~108 MHz

    reg render_rst = 1'b1;
    reg pixel_rst  = 1'b1;

    wire [9:0]  source_x, source_y;
    wire        source_ce, source_active, frame_tick, frame_boundary, line_tick;
    wire [11:0] disp_x, disp_y;
    wire [11:0] bridge_color, video_color;
    wire        pixel_scene_valid, display_ready;
    wire [47:0] display_meta;
    wire        hsync, vsync, de;

    localparam [47:0] TEST_META = 48'hCAFE_BABE_1234;

    // Deterministic synthetic pattern in render_clk domain (1-cycle pipeline to mimic line_buffer)
    reg [11:0] source_color;
    reg        source_valid;
    always @(posedge render_clk) begin
        source_valid <= source_active;
        source_color <= {source_x[5:2], source_y[4:1], (source_x[3:0] ^ source_y[3:0])};
    end

    rf_scanout_bridge #(
        .RENDER_WIDTH(RW), .RENDER_HEIGHT(RH),
        .DISP_H_ACTIVE(DW), .DISP_V_ACTIVE(DH),
        .DISP_H_TOTAL(H_TOT), .DISP_V_TOTAL(V_TOT),
        .SCALE_X(2), .SCALE_Y(2),
        .VIEWPORT_X0(0), .VIEWPORT_Y0(0),
        .COLOR_WIDTH(12),
        .PREP_CYCLES(400),
        .SOURCE_H_BLANK(16),
        .META_WORDS(4)
    ) u_bridge (
        .render_clk(render_clk), .render_rst(render_rst),
        .source_x(source_x), .source_y(source_y),
        .source_ce(source_ce), .source_active(source_active),
        .frame_tick(frame_tick), .frame_boundary(frame_boundary), .line_tick(line_tick),
        .source_color(source_color), .source_valid(source_valid),
        .next_line_ready(1'b1), .source_meta(TEST_META),
        .pixel_clk(pixel_clk), .pixel_rst(pixel_rst),
        .disp_x(disp_x), .disp_y(disp_y),
        .pixel_color(bridge_color), .pixel_scene_valid(pixel_scene_valid),
        .display_meta(display_meta), .display_ready(display_ready)
    );

    rf_video_timing #(
        .COLOR_WIDTH(12), .PIPE_DELAY(4), .CUSTOM_TIMING(1),
        .C_H_ACTIVE(DW), .C_H_FP(16), .C_H_SYNC(16), .C_H_BP(16), .C_H_POL(1),
        .C_V_ACTIVE(DH), .C_V_FP(4),  .C_V_SYNC(4),  .C_V_BP(8),  .C_V_POL(1)
    ) u_timing (
        .pixel_clk(pixel_clk), .pixel_rst(pixel_rst),
        .pixel_color(bridge_color),
        .x(disp_x), .y(disp_y),
        .active_raw(), .vblank_start(),
        .hsync(hsync), .vsync(vsync), .de(de),
        .video_color(video_color)
    );

    integer errors = 0;
    integer active_checked = 0;
    integer blank_checked  = 0;
    integer frames_seen    = 0;
    reg     prev_vsync     = 1'b0;
    reg [11:0] act_x, act_y;
    reg [11:0] expected;

    always @(posedge pixel_clk) begin
        if (!pixel_rst) begin
            prev_vsync <= vsync;
            if (!prev_vsync && vsync) begin
                frames_seen <= frames_seen + 1;
                act_x <= 0;
                act_y <= 0;
            end

            if (!de) begin
                blank_checked <= blank_checked + 1;
                if (video_color !== 12'd0) begin
                    $display("FAIL: Non-zero color %03h during blanking", video_color);
                    errors = errors + 1;
                end
            end else if (frames_seen >= 1 && display_ready) begin
                expected = {act_x[6:3], act_y[5:2], (act_x[4:1] ^ act_y[4:1])};
                if (video_color !== expected) begin
                    if (errors < 10)
                        $display("FAIL: Pixel mismatch at (%0d,%0d): got %03h, expected %03h",
                                 act_x, act_y, video_color, expected);
                    errors = errors + 1;
                end
                active_checked <= active_checked + 1;
                if (act_x == DW - 1) begin
                    act_x <= 0;
                    act_y <= act_y + 1;
                end else begin
                    act_x <= act_x + 1;
                end
            end
        end
    end

    initial begin
        repeat (10) @(posedge render_clk);
        render_rst = 1'b0;
        pixel_rst  = 1'b0;

        // Wait for 2 full frames
        wait (frames_seen == 2);
        repeat (20) @(posedge pixel_clk);

        if (!display_ready) begin
            $display("FAIL: display_ready never asserted");
            errors = errors + 1;
        end
        if (display_meta !== TEST_META) begin
            $display("FAIL: Metadata mailbox mismatch: got %012h, expected %012h", display_meta, TEST_META);
            errors = errors + 1;
        end
        if (active_checked != DW * DH) begin
            $display("FAIL: Expected %0d active pixels checked, got %0d", DW * DH, active_checked);
            errors = errors + 1;
        end

        $display("INFO: Checked %0d active pixels, %0d blank clocks, meta=%012h",
                 active_checked, blank_checked, display_meta);
        if (errors == 0)
            $display("PASS: tb_rf_scanout_bridge");
        else
            $display("FAIL: tb_rf_scanout_bridge (%0d errors)", errors);
        $finish;
    end
endmodule
