`timescale 1ns/1ps
`include "rf_defs.vh"

// Testbench: Verifies rf_raster_engine across two FPGA profiles in lockstep:
//   - COMPACT  (NUM_STRIPS = 2, TRI_CAPACITY = 256, Artix-7 35T/50T)
//   - BALANCED (NUM_STRIPS = 4, TRI_CAPACITY = 512, Artix-7 75T/100T)
// Confirms depth occlusion, strip boundary continuity, zero overflow, and
// 100% bit-identical pixel output between 2-strip and 4-strip engines.
module tb_rf_raster_core;
    localparam integer W = 320;
    localparam integer H = 64;
    localparam [11:0]  BG = 12'h112;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg frame_tick = 1'b0;
    reg frame_boundary = 1'b0;
    reg line_tick = 1'b0;
    reg [9:0] pixel_x = 0, pixel_y = 0;
    reg video_active = 1'b0;

    reg tri_valid = 1'b0, tri_frame_done = 1'b0;
    reg signed [19:0] tri_x0, tri_y0, tri_z0;
    reg signed [19:0] tri_x1, tri_y1, tri_z1;
    reg signed [19:0] tri_x2, tri_y2, tri_z2;
    reg [3:0] tri_mat, tri_attr;

    wire [11:0] rgb_2s, rgb_4s;
    wire rdy_2s, rdy_4s, pub_2s, pub_4s, nlr_2s, nlr_4s, ovf_2s, ovf_4s;
    wire [15:0] cyc_2s, cyc_4s;

    rf_raster_engine #(
        .RENDER_WIDTH(W), .RENDER_HEIGHT(H),
        .NUM_STRIPS(2), .TRI_CAPACITY(256),
        .COLOR_WIDTH(12), .BACKGROUND_COLOR(BG)
    ) u_compact_2s (
        .clk(clk), .rst(rst),
        .frame_tick(frame_tick), .frame_boundary(frame_boundary), .line_tick(line_tick),
        .pixel_x(pixel_x), .pixel_y(pixel_y), .video_active(video_active),
        .tri_valid(tri_valid), .tri_ready(), .tri_frame_done(tri_frame_done),
        .tri_x0(tri_x0), .tri_y0(tri_y0), .tri_z0(tri_z0),
        .tri_x1(tri_x1), .tri_y1(tri_y1), .tri_z1(tri_z1),
        .tri_x2(tri_x2), .tri_y2(tri_y2), .tri_z2(tri_z2),
        .tri_material(tri_mat), .tri_attr(tri_attr),
        .aux_line_start(), .aux_render_y(), .aux_cancel(),
        .aux_request_ready(1'b1), .aux_frag_valid(1'b0), .aux_frag_ready(),
        .aux_frag_x(10'd0), .aux_frag_y(10'd0), .aux_frag_depth(20'sd0),
        .aux_frag_color(12'd0), .aux_line_done(1'b1),
        .scene_color(rgb_2s), .scene_ready(rdy_2s),
        .frame_published(pub_2s), .frame_draw(),
        .next_line_ready(nlr_2s), .line_overflow(ovf_2s), .cache_overflow(),
        .last_max_line_cycles(cyc_2s), .frame_tri_count()
    );

    rf_raster_engine #(
        .RENDER_WIDTH(W), .RENDER_HEIGHT(H),
        .NUM_STRIPS(4), .TRI_CAPACITY(512),
        .COLOR_WIDTH(12), .BACKGROUND_COLOR(BG)
    ) u_balanced_4s (
        .clk(clk), .rst(rst),
        .frame_tick(frame_tick), .frame_boundary(frame_boundary), .line_tick(line_tick),
        .pixel_x(pixel_x), .pixel_y(pixel_y), .video_active(video_active),
        .tri_valid(tri_valid), .tri_ready(), .tri_frame_done(tri_frame_done),
        .tri_x0(tri_x0), .tri_y0(tri_y0), .tri_z0(tri_z0),
        .tri_x1(tri_x1), .tri_y1(tri_y1), .tri_z1(tri_z1),
        .tri_x2(tri_x2), .tri_y2(tri_y2), .tri_z2(tri_z2),
        .tri_material(tri_mat), .tri_attr(tri_attr),
        .aux_line_start(), .aux_render_y(), .aux_cancel(),
        .aux_request_ready(1'b1), .aux_frag_valid(1'b0), .aux_frag_ready(),
        .aux_frag_x(10'd0), .aux_frag_y(10'd0), .aux_frag_depth(20'sd0),
        .aux_frag_color(12'd0), .aux_line_done(1'b1),
        .scene_color(rgb_4s), .scene_ready(rdy_4s),
        .frame_published(pub_4s), .frame_draw(),
        .next_line_ready(nlr_4s), .line_overflow(ovf_4s), .cache_overflow(),
        .last_max_line_cycles(cyc_4s), .frame_tri_count()
    );

    // Helper: screen pixel (px, py) to signed Q10.10 centered offset
    function signed [19:0] sx;
        input integer px;
        begin sx = (px - (W / 2)) <<< 10; end
    endfunction
    function signed [19:0] sy;
        input integer py;
        begin sy = (py - (H / 2)) <<< 10; end
    endfunction
    function signed [19:0] sz;
        input integer pz;
        begin sz = pz <<< 10; end
    endfunction

    task send_tri;
        input integer x0, y0, z0, x1, y1, z1, x2, y2, z2;
        input [3:0] mat, attr;
        begin
            @(negedge clk);
            tri_valid = 1'b1;
            tri_x0 = sx(x0); tri_y0 = sy(y0); tri_z0 = sz(z0);
            tri_x1 = sx(x1); tri_y1 = sy(y1); tri_z1 = sz(z1);
            tri_x2 = sx(x2); tri_y2 = sy(y2); tri_z2 = sz(z2);
            tri_mat = mat; tri_attr = attr;
            @(negedge clk);
            tri_valid = 1'b0;
        end
    endtask

    integer row, col, wait_c;
    integer errors = 0;
    integer cnt_bg = 0, cnt_blue = 0, cnt_red = 0, cnt_green = 0;

    initial begin
        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (2) @(posedge clk);

        // Start frame preparation
        @(negedge clk); frame_tick = 1'b1;
        @(negedge clk); frame_tick = 1'b0;

        // Triangle 1 (Mid depth Z=+50, Azure 12'h48F): spans x=40..280, y=8..56 (CCW in Y-down)
        send_tri(40, 56, 50,   280, 56, 50,   160, 8, 50,   4'd3, 4'd2);
        // Triangle 2 (Near depth Z=-20, Crimson 12'hE44): spans x=100..220, y=20..52 (crosses x=160 & x=80/160/240)
        send_tri(100, 52, -20, 220, 52, -20,  160, 20, -20, 4'd3, 4'd0);
        // Triangle 3 (Far depth Z=+100, Emerald 12'h4D6): completely behind Triangle 1 -> MUST be occluded!
        send_tri(120, 50, 100, 200, 50, 100,  160, 26, 100, 4'd3, 4'd1);

        @(negedge clk); tri_frame_done = 1'b1;
        @(negedge clk); tri_frame_done = 1'b0;

        // Wait for row 0 to finish rasterizing in both 2-strip and 4-strip engines
        wait_c = 0;
        while (!(rdy_2s && rdy_4s && nlr_2s && nlr_4s) && wait_c < 4000) begin
            @(posedge clk);
            wait_c = wait_c + 1;
        end
        // Give row 0 enough time to render (wait until both line_buffers ready)
        repeat (1500) @(posedge clk);

        // Publish row 0
        @(negedge clk); frame_boundary = 1'b1;
        @(negedge clk); frame_boundary = 1'b0;

        for (row = 0; row < H; row = row + 1) begin
            pixel_y = row[9:0];
            for (col = 0; col < W; col = col + 1) begin
                @(negedge clk);
                pixel_x      = col[9:0];
                video_active = 1'b1;
                @(posedge clk); // BRAM samples col
                @(posedge clk); // rgb_2s and rgb_4s valid for col
                #1;
                if (rgb_2s !== rgb_4s) begin
                    $display("FAIL: Strip mismatch at (%0d,%0d): 2-strip=%03h vs 4-strip=%03h",
                             col, row, rgb_2s, rgb_4s);
                    errors = errors + 1;
                end
                if (rgb_4s == BG)          cnt_bg    = cnt_bg + 1;
                else if (rgb_4s == 12'h48F) cnt_blue  = cnt_blue + 1;
                else if (rgb_4s == 12'hE44) cnt_red   = cnt_red + 1;
                else if (rgb_4s == 12'h4D6) cnt_green = cnt_green + 1;
                else begin
                    $display("FAIL: Unexpected color %03h at (%0d,%0d)", rgb_4s, col, row);
                    errors = errors + 1;
                end
                if (ovf_2s || ovf_4s) begin
                    $display("FAIL: Line overflow detected at row %0d", row);
                    errors = errors + 1;
                end
            end
            @(negedge clk);
            video_active = 1'b0;

            // Wait until next line is ready in both engines before advancing
            wait_c = 0;
            while (!(nlr_2s && nlr_4s) && wait_c < 3000) begin
                @(posedge clk);
                wait_c = wait_c + 1;
            end
            if (wait_c >= 3000) begin
                $display("FAIL: Timeout waiting for next_line_ready after row %0d", row);
                errors = errors + 1;
            end
            if (row < H - 1) begin
                @(negedge clk); line_tick = 1'b1;
                @(negedge clk); line_tick = 1'b0;
            end
        end

        $display("INFO: Pixel counts: BG=%0d, Azure(mid)=%0d, Crimson(near)=%0d, Emerald(far/occluded)=%0d",
                 cnt_bg, cnt_blue, cnt_red, cnt_green);
        if (cnt_red == 0 || cnt_blue == 0 || cnt_bg == 0) begin
            $display("FAIL: Missing expected triangle/background pixels");
            errors = errors + 1;
        end
        if (cnt_green != 0) begin
            $display("FAIL: Occluded far triangle leaked %0d pixels through Z-buffer!", cnt_green);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("PASS: tb_rf_raster_core");
        else
            $display("FAIL: tb_rf_raster_core (%0d errors)", errors);
        $finish;
    end
endmodule
