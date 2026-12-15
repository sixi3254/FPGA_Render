`timescale 1ns/1ps
`include "rf_defs.vh"
`include "rf_profiles.vh"

// Reference Board-Level Top Module for AMD/Xilinx 7-Series VGA Boards
// (Nexys A7-100T, Nexys A7-50T, Basys 3 35T, Arty A7, etc.).
//
// Switches:
//   sw[0] = 1: Display built-in color-bar / grid calibration pattern
//   sw[1] = 1: Pause 3D cube rotation animation
//   sw[2] = 1: Enable radial fog/vignette post-processing effect
//   sw[3] = 1: Boost display brightness (1.25x gain)
module demo_board_top #(
    parameter integer FPGA_PROFILE   = `RF_PROFILE_BALANCED,
    parameter integer VIDEO_MODE     = `RF_VIDEO_SXGA_1280X1024,
    parameter integer RST_ACTIVE_LOW = 1,
    parameter integer SIM_BYPASS_MMCM = 0
) (
    input  wire       sys_clk,
    input  wire       rst_n,
    input  wire [3:0] sw,
    output wire       vga_hsync,
    output wire       vga_vsync,
    output wire [3:0] vga_r,
    output wire [3:0] vga_g,
    output wire [3:0] vga_b
);
    localparam integer VTX_BITS = `RF_PROFILE_VTX_BITS(FPGA_PROFILE);

    wire render_clk, render_rst, pixel_clk, pixel_rst, mmcm_locked;
    wire frame_tick, frame_boundary;

    // Synchronize board switches into render_clk domain
    (* ASYNC_REG = "TRUE" *) reg [3:0] sw_meta, sw_sync;
    always @(posedge render_clk) begin
        if (render_rst) begin
            sw_meta <= 4'd0;
            sw_sync <= 4'd0;
        end else begin
            sw_meta <= sw;
            sw_sync <= sw_meta;
        end
    end

    wire [9*`RF_COEFF_WIDTH-1:0]      model_matrix, camera_matrix;
    wire signed [`RF_COORD_WIDTH-1:0] model_tx, model_ty, model_tz;
    wire signed [`RF_COORD_WIDTH-1:0] camera_tx, camera_ty, camera_tz;
    wire [VTX_BITS:0]                 mesh_vertex_count;
    wire [10:0]                       mesh_tri_count;
    wire [VTX_BITS-1:0]               vtx_addr, tri_i0, tri_i1, tri_i2;
    wire signed [`RF_COORD_WIDTH-1:0] vtx_x, vtx_y, vtx_z;
    wire [9:0]                        tri_addr;
    wire [`RF_MAT_WIDTH-1:0]          tri_in_material;
    wire [`RF_ATTR_WIDTH-1:0]         tri_in_attr;

    demo_cube_scene #(
        .VTX_ADDR_BITS(VTX_BITS),
        .TRI_ADDR_BITS(10)
    ) u_scene (
        .clk(render_clk),
        .rst(render_rst),
        .frame_tick(frame_tick),
        .animate_en(!sw_sync[1]),
        .model_matrix(model_matrix),
        .model_tx(model_tx), .model_ty(model_ty), .model_tz(model_tz),
        .camera_matrix(camera_matrix),
        .camera_tx(camera_tx), .camera_ty(camera_ty), .camera_tz(camera_tz),
        .mesh_vertex_count(mesh_vertex_count),
        .mesh_tri_count(mesh_tri_count),
        .vtx_addr(vtx_addr),
        .vtx_x(vtx_x), .vtx_y(vtx_y), .vtx_z(vtx_z),
        .tri_addr(tri_addr),
        .tri_i0(tri_i0), .tri_i1(tri_i1), .tri_i2(tri_i2),
        .tri_in_material(tri_in_material),
        .tri_in_attr(tri_in_attr)
    );

    wire [11:0] video_rgb;

    rf_render_system #(
        .FPGA_PROFILE(FPGA_PROFILE),
        .RENDER_WIDTH(640),
        .RENDER_HEIGHT(480),
        .COLOR_WIDTH(`RF_COLOR_RGB444),
        .BACKGROUND_COLOR(12'h112),
        .BORDER_COLOR(12'h000),
        .VIDEO_MODE(VIDEO_MODE),
        .RST_ACTIVE_LOW(RST_ACTIVE_LOW),
        .SIM_BYPASS_MMCM(SIM_BYPASS_MMCM),
        .USE_EXTERNAL_TRI_STREAM(0),
        .TRI_ADDR_BITS(10)
    ) u_render_sys (
        .sys_clk(sys_clk),
        .sys_rst_in(rst_n),
        .render_clk(render_clk),
        .render_rst(render_rst),
        .pixel_clk(pixel_clk),
        .pixel_rst(pixel_rst),
        .mmcm_locked(mmcm_locked),
        .frame_tick(frame_tick),
        .frame_boundary(frame_boundary),
        .test_pattern_en(sw_sync[0]),
        .display_gain(sw_sync[3] ? 5'd20 : 5'd16),
        .vignette_enable(sw_sync[2]),
        .focus_x(10'd320),
        .focus_y(10'd240),
        .frame_meta_in(48'd0),
        .model_matrix(model_matrix),
        .model_tx(model_tx), .model_ty(model_ty), .model_tz(model_tz),
        .camera_matrix(camera_matrix),
        .camera_tx(camera_tx), .camera_ty(camera_ty), .camera_tz(camera_tz),
        .mesh_vertex_count(mesh_vertex_count),
        .mesh_tri_count(mesh_tri_count),
        .vtx_addr(vtx_addr),
        .vtx_x(vtx_x), .vtx_y(vtx_y), .vtx_z(vtx_z),
        .tri_addr(tri_addr),
        .tri_i0(tri_i0), .tri_i1(tri_i1), .tri_i2(tri_i2),
        .tri_in_material(tri_in_material),
        .tri_in_attr(tri_in_attr),
        .ext_tri_valid(1'b0),
        .ext_tri_ready(),
        .ext_tri_frame_done(1'b0),
        .ext_tri_x0(20'sd0), .ext_tri_y0(20'sd0), .ext_tri_z0(20'sd0),
        .ext_tri_x1(20'sd0), .ext_tri_y1(20'sd0), .ext_tri_z1(20'sd0),
        .ext_tri_x2(20'sd0), .ext_tri_y2(20'sd0), .ext_tri_z2(20'sd0),
        .ext_tri_material(4'd0), .ext_tri_attr(4'd0),
        .aux_line_start(), .aux_render_y(), .aux_cancel(),
        .aux_request_ready(1'b1),
        .aux_frag_valid(1'b0), .aux_frag_ready(),
        .aux_frag_x(10'd0), .aux_frag_y(10'd0),
        .aux_frag_depth(20'sd0), .aux_frag_color(12'd0),
        .aux_line_done(1'b1),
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
