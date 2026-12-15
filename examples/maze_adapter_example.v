`timescale 1ns/1ps
`include "rf_defs.vh"
`include "rf_profiles.vh"

// Reference Integration Adapter showing how an external custom geometry engine
// (such as FPGA_Motion_System's rtl/render/member_a/geometry_top.v) plugs directly
// into rf_render_system via USE_EXTERNAL_TRI_STREAM=1 + ENABLE_AUX_PASS=1,
// without modifying the framework internals.
module maze_adapter_example #(
    parameter integer FPGA_PROFILE = `RF_PROFILE_BALANCED,
    parameter integer VIDEO_MODE   = `RF_VIDEO_SXGA_1280X1024
) (
    input  wire       sys_clk,
    input  wire       rst_n,

    // External geometry frontend stream (wire-compatible with geometry_top)
    output wire       geo_clk,
    output wire       geo_rst,
    output wire       geo_frame_tick,
    input  wire                              ext_tri_valid,
    output wire                              ext_tri_ready,
    input  wire                              ext_tri_frame_done,
    input  wire signed [`RF_COORD_WIDTH-1:0] ext_tri_x0, ext_tri_y0, ext_tri_z0,
    input  wire signed [`RF_COORD_WIDTH-1:0] ext_tri_x1, ext_tri_y1, ext_tri_z1,
    input  wire signed [`RF_COORD_WIDTH-1:0] ext_tri_x2, ext_tri_y2, ext_tri_z2,
    input  wire [3:0]                        ext_tri_material,
    input  wire [3:0]                        ext_tri_flags,

    // Optional procedural sprite pass (e.g. ball_render_2p5d)
    output wire       ball_line_start,
    output wire [9:0] ball_render_y,
    output wire       ball_cancel,
    input  wire       ball_request_ready,
    input  wire       ball_frag_valid,
    output wire       ball_frag_ready,
    input  wire [9:0] ball_frag_x, ball_frag_y,
    input  wire signed [`RF_COORD_WIDTH-1:0] ball_frag_depth,
    input  wire [11:0] ball_frag_rgb,
    input  wire       ball_line_done,

    // Adaptive brightness & optional fog focus (e.g. from Pmod ALS & ball screen pos)
    input  wire [4:0] display_gain,
    input  wire       fog_enable,
    input  wire [9:0] fog_focus_x,
    input  wire [9:0] fog_focus_y,

    // VGA Physical Output
    output wire       vga_hsync,
    output wire       vga_vsync,
    output wire [3:0] vga_r,
    output wire [3:0] vga_g,
    output wire [3:0] vga_b
);
    wire [11:0] video_rgb;

    rf_render_system #(
        .FPGA_PROFILE(FPGA_PROFILE),
        .RENDER_WIDTH(640),
        .RENDER_HEIGHT(480),
        .COLOR_WIDTH(`RF_COLOR_RGB444),
        .BACKGROUND_COLOR(12'h112),
        .VIDEO_MODE(VIDEO_MODE),
        .USE_EXTERNAL_TRI_STREAM(1),
        .ENABLE_VIGNETTE(1),
        .ENABLE_AUX_PASS(1)
    ) u_sys (
        .sys_clk(sys_clk),
        .sys_rst_in(rst_n),
        .render_clk(geo_clk),
        .render_rst(geo_rst),
        .pixel_clk(),
        .pixel_rst(),
        .mmcm_locked(),
        .frame_tick(geo_frame_tick),
        .frame_boundary(),
        .test_pattern_en(1'b0),
        .display_gain(display_gain),
        .vignette_enable(fog_enable),
        .focus_x(fog_focus_x),
        .focus_y(fog_focus_y),
        .frame_meta_in(48'd0),
        .model_matrix(`RF_IDENTITY_MAT3),
        .model_tx(20'sd0), .model_ty(20'sd0), .model_tz(20'sd0),
        .camera_matrix(`RF_CAMERA_OBLIQUE_60_MAT3),
        .camera_tx(20'sd0), .camera_ty(20'sd0), .camera_tz(20'sd0),
        .mesh_vertex_count(0),
        .mesh_tri_count(0),
        .vtx_addr(), .vtx_x(20'sd0), .vtx_y(20'sd0), .vtx_z(20'sd0),
        .tri_addr(), .tri_i0(0), .tri_i1(0), .tri_i2(0),
        .tri_in_material(4'd0), .tri_in_attr(4'd0),
        .ext_tri_valid(ext_tri_valid),
        .ext_tri_ready(ext_tri_ready),
        .ext_tri_frame_done(ext_tri_frame_done),
        .ext_tri_x0(ext_tri_x0), .ext_tri_y0(ext_tri_y0), .ext_tri_z0(ext_tri_z0),
        .ext_tri_x1(ext_tri_x1), .ext_tri_y1(ext_tri_y1), .ext_tri_z1(ext_tri_z1),
        .ext_tri_x2(ext_tri_x2), .ext_tri_y2(ext_tri_y2), .ext_tri_z2(ext_tri_z2),
        .ext_tri_material(ext_tri_material),
        .ext_tri_attr(ext_tri_flags),
        .aux_line_start(ball_line_start),
        .aux_render_y(ball_render_y),
        .aux_cancel(ball_cancel),
        .aux_request_ready(ball_request_ready),
        .aux_frag_valid(ball_frag_valid),
        .aux_frag_ready(ball_frag_ready),
        .aux_frag_x(ball_frag_x), .aux_frag_y(ball_frag_y),
        .aux_frag_depth(ball_frag_depth), .aux_frag_color(ball_frag_rgb),
        .aux_line_done(ball_line_done),
        .render_x(), .render_y(), .render_active(),
        .render_ovl_valid(1'b0), .render_ovl_color(12'd0),
        .disp_x(), .disp_y(), .display_meta(), .display_ready(),
        .pix_ovl_valid(1'b0), .pix_ovl_color(12'd0),
        .video_hsync(vga_hsync),
        .video_vsync(vga_vsync),
        .video_de(),
        .video_color(video_rgb),
        .scene_ready(), .frame_published(),
        .line_overflow(), .cache_overflow(),
        .last_max_line_cycles(), .frame_tri_count()
    );

    assign {vga_r, vga_g, vga_b} = video_rgb;
endmodule
