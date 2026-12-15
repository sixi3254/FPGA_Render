`timescale 1ns/1ps
`include "rf_defs.vh"
`include "rf_profiles.vh"

// End-to-End System Testbench:
// Renders a full 3D rotating multicolored cube + checkerboard floor through
// the complete rf_render_system (320x240 render -> 640x480 2x VGA scanout,
// Artix-7 COMPACT 2-strip profile, dual-clock 100 MHz -> 25 MHz CDC bridge).
// Captures the complete 640x480 frame to rf_e2e_frame.ppm and checks sync,
// blanking, zero overflow, and multi-face rendered color coverage.
module tb_rf_system_e2e;
    localparam integer VTX_BITS = `RF_PROFILE_VTX_BITS(`RF_PROFILE_COMPACT);

    reg sys_clk = 1'b0;
    always #5 sys_clk = ~sys_clk; // 100 MHz

    reg rst_n = 1'b0;

    wire render_clk, render_rst, pixel_clk, pixel_rst, mmcm_locked;
    wire frame_tick, frame_boundary;
    wire [9*`RF_COEFF_WIDTH-1:0]      model_matrix, camera_matrix;
    wire signed [`RF_COORD_WIDTH-1:0] model_tx, model_ty, model_tz;
    wire signed [`RF_COORD_WIDTH-1:0] camera_tx, camera_ty, camera_tz;
    wire [VTX_BITS:0]                 mesh_vtx_cnt;
    wire [9:0]                        tri_addr;
    wire [10:0]                       mesh_tri_cnt;
    wire [VTX_BITS-1:0]               vtx_addr, tri_i0, tri_i1, tri_i2;
    wire signed [`RF_COORD_WIDTH-1:0] vtx_x, vtx_y, vtx_z;
    wire [`RF_MAT_WIDTH-1:0]          tri_in_mat;
    wire [`RF_ATTR_WIDTH-1:0]         tri_in_attr;

    demo_cube_scene #(
        .VTX_ADDR_BITS(VTX_BITS),
        .TRI_ADDR_BITS(10),
        .INIT_YAW(8'd24),
        .INIT_PITCH(8'd18),
        .YAW_STEP(8'd0),
        .PITCH_STEP(8'd0)
    ) u_scene (
        .clk(render_clk), .rst(render_rst),
        .frame_tick(frame_tick), .animate_en(1'b0),
        .model_matrix(model_matrix),
        .model_tx(model_tx), .model_ty(model_ty), .model_tz(model_tz),
        .camera_matrix(camera_matrix),
        .camera_tx(camera_tx), .camera_ty(camera_ty), .camera_tz(camera_tz),
        .mesh_vertex_count(mesh_vtx_cnt), .mesh_tri_count(mesh_tri_cnt),
        .vtx_addr(vtx_addr), .vtx_x(vtx_x), .vtx_y(vtx_y), .vtx_z(vtx_z),
        .tri_addr(tri_addr), .tri_i0(tri_i0), .tri_i1(tri_i1), .tri_i2(tri_i2),
        .tri_in_material(tri_in_mat), .tri_in_attr(tri_in_attr)
    );

    wire video_hsync, video_vsync, video_de;
    wire [11:0] video_color;
    wire scene_ready, frame_published, line_overflow, cache_overflow, display_ready;
    wire [15:0] last_max_cycles;
    wire [8:0]  frame_tri_count;

    rf_render_system #(
        .FPGA_PROFILE(`RF_PROFILE_COMPACT),
        .RENDER_WIDTH(320),
        .RENDER_HEIGHT(240),
        .COLOR_WIDTH(`RF_COLOR_RGB444),
        .BACKGROUND_COLOR(12'h112),
        .BORDER_COLOR(12'h000),
        .VIDEO_MODE(`RF_VIDEO_VGA_640X480),
        .SCALE_X(2),
        .SCALE_Y(2),
        .PREP_CYCLES(12000),
        .SOURCE_H_BLANK(64),
        .RST_ACTIVE_LOW(1),
        .SIM_BYPASS_MMCM(1),
        .USE_EXTERNAL_TRI_STREAM(0),
        .TRI_ADDR_BITS(10),
        .SCALE_NUM(45),
        .SCALE_DEN(100)
    ) u_dut (
        .sys_clk(sys_clk), .sys_rst_in(rst_n),
        .render_clk(render_clk), .render_rst(render_rst),
        .pixel_clk(pixel_clk), .pixel_rst(pixel_rst),
        .mmcm_locked(mmcm_locked),
        .frame_tick(frame_tick), .frame_boundary(frame_boundary),
        .test_pattern_en(1'b0),
        .display_gain(5'd16),
        .vignette_enable(1'b0),
        .focus_x(10'd160), .focus_y(10'd120),
        .frame_meta_in(48'h1234_5678_9ABC),
        .model_matrix(model_matrix),
        .model_tx(model_tx), .model_ty(model_ty), .model_tz(model_tz),
        .camera_matrix(camera_matrix),
        .camera_tx(camera_tx), .camera_ty(camera_ty), .camera_tz(camera_tz),
        .mesh_vertex_count(mesh_vtx_cnt), .mesh_tri_count(mesh_tri_cnt),
        .vtx_addr(vtx_addr), .vtx_x(vtx_x), .vtx_y(vtx_y), .vtx_z(vtx_z),
        .tri_addr(tri_addr), .tri_i0(tri_i0), .tri_i1(tri_i1), .tri_i2(tri_i2),
        .tri_in_material(tri_in_mat), .tri_in_attr(tri_in_attr),
        .ext_tri_valid(1'b0), .ext_tri_ready(), .ext_tri_frame_done(1'b0),
        .ext_tri_x0(20'sd0), .ext_tri_y0(20'sd0), .ext_tri_z0(20'sd0),
        .ext_tri_x1(20'sd0), .ext_tri_y1(20'sd0), .ext_tri_z1(20'sd0),
        .ext_tri_x2(20'sd0), .ext_tri_y2(20'sd0), .ext_tri_z2(20'sd0),
        .ext_tri_material(4'd0), .ext_tri_attr(4'd0),
        .aux_line_start(), .aux_render_y(), .aux_cancel(),
        .aux_request_ready(1'b1), .aux_frag_valid(1'b0), .aux_frag_ready(),
        .aux_frag_x(10'd0), .aux_frag_y(10'd0), .aux_frag_depth(20'sd0),
        .aux_frag_color(12'd0), .aux_line_done(1'b1),
        .render_x(), .render_y(), .render_active(),
        .render_ovl_valid(1'b0), .render_ovl_color(12'd0),
        .disp_x(), .disp_y(), .display_meta(), .display_ready(display_ready),
        .pix_ovl_valid(1'b0), .pix_ovl_color(12'd0),
        .video_hsync(video_hsync), .video_vsync(video_vsync),
        .video_de(video_de), .video_color(video_color),
        .scene_ready(scene_ready), .frame_published(frame_published),
        .line_overflow(line_overflow), .cache_overflow(cache_overflow),
        .last_max_line_cycles(last_max_cycles), .frame_tri_count(frame_tri_count)
    );

    integer fd;
    integer errors = 0;
    integer active_pixels = 0;
    integer cube_face0_px = 0, cube_face2_px = 0, cube_face5_px = 0, bg_px = 0, other_px = 0;
    integer vsync_count = 0;
    reg prev_vsync = 1'b1; // VGA VSYNC is active-low
    reg capturing = 1'b0;
    reg capture_done = 1'b0;

    always @(posedge render_clk) begin
        if (!render_rst) begin
            if (line_overflow || cache_overflow) begin
                $display("FAIL: Overflow asserted (line=%b cache=%b)", line_overflow, cache_overflow);
                errors = errors + 1;
            end
        end
    end

    always @(posedge pixel_clk) begin
        if (!pixel_rst) begin
            prev_vsync <= video_vsync;
            // Detect start of active frame on rising edge of active-low VSYNC
            if (!prev_vsync && video_vsync) begin
                vsync_count <= vsync_count + 1;
                if (vsync_count == 0) begin
                    capturing <= 1'b1;
                end else if (capturing) begin
                    capturing    <= 1'b0;
                    capture_done <= 1'b1;
                end
            end

            if (!video_de && video_color !== 12'd0) begin
                $display("FAIL: Non-zero RGB %03h during VGA blanking!", video_color);
                errors = errors + 1;
            end

            if (capturing && video_de) begin
                active_pixels <= active_pixels + 1;
                if (video_color == 12'h112)      bg_px         <= bg_px + 1;
                else if (video_color == 12'hE44) cube_face0_px <= cube_face0_px + 1;
                else if (video_color == 12'h48F) cube_face2_px <= cube_face2_px + 1;
                else if (video_color == 12'hD5C) cube_face5_px <= cube_face5_px + 1;
                else                             other_px      <= other_px + 1;

                if (fd != 0)
                    $fwrite(fd, "%0d %0d %0d\n",
                            {video_color[11:8], video_color[11:8]},
                            {video_color[7:4],  video_color[7:4]},
                            {video_color[3:0],  video_color[3:0]});
            end
        end
    end

    initial begin
        fd = $fopen("rf_e2e_frame.ppm", "w");
        if (fd != 0)
            $fwrite(fd, "P3\n640 480\n255\n");

        repeat (10) @(posedge sys_clk);
        rst_n = 1'b1;

        wait (capture_done);
        repeat (10) @(posedge pixel_clk);
        if (fd != 0)
            $fclose(fd);

        $display("INFO: E2E captured %0d active pixels, frame_tris=%0d, max_line_cycles=%0d",
                 active_pixels, frame_tri_count, last_max_cycles);
        $display("INFO: Pixel histogram: BG=%0d, CrimsonFace=%0d, AzureFace=%0d, MagentaFace=%0d, Checker/Other=%0d",
                 bg_px, cube_face0_px, cube_face2_px, cube_face5_px, other_px);

        if (active_pixels != 640 * 480) begin
            $display("FAIL: Expected 307200 active pixels, got %0d", active_pixels);
            errors = errors + 1;
        end
        if (cube_face0_px == 0 || (cube_face2_px + cube_face5_px + other_px) == 0 || bg_px == 0) begin
            $display("FAIL: Expected visible multi-face cube + floor + background pixels");
            errors = errors + 1;
        end
        if (!display_ready || !mmcm_locked) begin
            $display("FAIL: System not ready (display_ready=%b, mmcm_locked=%b)", display_ready, mmcm_locked);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("PASS: tb_rf_system_e2e");
        else
            $display("FAIL: tb_rf_system_e2e (%0d errors)", errors);
        $finish;
    end
endmodule
