`ifndef RF_DEFS_VH
`define RF_DEFS_VH

// ============================================================================
// FPGA Image Rendering Framework - Core Definitions (Verilog-2001)
// Target Family: AMD/Xilinx 7-Series (Artix-7 / Spartan-7 / Kintex-7 / Zynq-7000)
// ============================================================================

// Fixed-point 3D/Screen Coordinate Format: Signed Q10.10 (20-bit)
// Screen X/Y are offsets from render viewport center (RENDER_W/2, RENDER_H/2),
// right/down positive. Signed Q10.10 supports render widths/heights up to 1024.
`define RF_COORD_WIDTH      20
`define RF_COORD_FRAC       10
`define RF_DELTA_WIDTH      (`RF_COORD_WIDTH + 1)
`define RF_AREA_WIDTH       (2 * `RF_DELTA_WIDTH + 1)
`define RF_EDGE_STEP_WIDTH  (`RF_DELTA_WIDTH + `RF_COORD_FRAC)

// Fixed-point Matrix Coefficient Format: Signed Q2.16 (18-bit, DSP48E1 B-port aligned)
`define RF_COEFF_WIDTH      18
`define RF_COEFF_FRAC       16
`define RF_PRODUCT_WIDTH    (`RF_COORD_WIDTH + `RF_COEFF_WIDTH)
`define RF_ACCUM_WIDTH      (`RF_PRODUCT_WIDTH + 2)

// Triangle Material & Surface Attribute Fields (wire-compatible with FPGA_Motion_System)
`define RF_MAT_WIDTH        4
`define RF_ATTR_WIDTH       4
`define RF_TRI_PAYLOAD_W    (9 * `RF_COORD_WIDTH + `RF_MAT_WIDTH + `RF_ATTR_WIDTH)

// Preprocessed triangle setup record width:
// {min_x[9:0], max_x[9:0], min_y[9:0], max_y[9:0],
//  edge_origin[3*43-1:0], edge_step_x[3*31-1:0], edge_step_y[3*31-1:0],
//  edge_inclusive[2:0], area[42:0], depth_anchor[59:0],
//  depth_dx[42:0], depth_dy[42:0], material[3:0], attr[3:0]}
// = 40 + 129 + 93 + 93 + 3 + 43 + 60 + 43 + 43 + 8 = 555 bits
`define RF_SETUP_RECORD_W   (40 + 3*`RF_AREA_WIDTH + 6*`RF_EDGE_STEP_WIDTH + 3 + `RF_AREA_WIDTH + 3*`RF_COORD_WIDTH + 2*`RF_AREA_WIDTH + `RF_MAT_WIDTH + `RF_ATTR_WIDTH)

// Standard Identity and Default 60-deg Oblique Top-Down Camera Matrix (Q2.16)
`define RF_IDENTITY_MAT3 { \
    18'sd65536, 18'sd0,     18'sd0, \
    18'sd0,     18'sd65536, 18'sd0, \
    18'sd0,     18'sd0,     18'sd65536 }

`define RF_CAMERA_OBLIQUE_60_MAT3 { \
    18'sd65536, 18'sd0,     18'sd0, \
    18'sd0,     18'sd56756, 18'sd32768, \
    18'sd0,     18'sd32768, -18'sd56756 }

// Backface Culling Modes
`define RF_CULL_NONE        2'd0
`define RF_CULL_BACK_CCW    2'd1  // Screen-front is CCW (negative signed area in Y-down coords)
`define RF_CULL_FRONT_CW    2'd2  // Screen-front is CW  (positive signed area in Y-down coords)

// Depth Comparison Modes
`define RF_DEPTH_LESS       2'd0  // Smaller signed Z is nearer; tie keeps first fragment
`define RF_DEPTH_LEQUAL     2'd1  // Smaller or equal signed Z overwrites
`define RF_DEPTH_ALWAYS     2'd2  // Disable Z-test (painter's order)

// Supported Standard Display Timing Modes
`define RF_VIDEO_VGA_640X480    3'd0  // 640x480  @ 60 Hz (25.0 MHz approx / 25.175 MHz)
`define RF_VIDEO_SVGA_800X600   3'd1  // 800x600  @ 60 Hz (40.0 MHz)
`define RF_VIDEO_XGA_1024X768   3'd2  // 1024x768 @ 60 Hz (65.0 MHz)
`define RF_VIDEO_HD_1280X720    3'd3  // 1280x720 @ 60 Hz (74.25 MHz)
`define RF_VIDEO_SXGA_1280X1024 3'd4  // 1280x1024 @ 60 Hz (108.0 MHz)

// Standard Color Format Bit Widths
`define RF_COLOR_RGB444     12
`define RF_COLOR_RGB565     16
`define RF_COLOR_RGB888     24

// Standard Triangle Stream Interface Macros
// Handshake on posedge clk when tri_valid && tri_ready. Hold payload while stalled.
// tri_frame_done pulses 1 cycle after the last triangle (or immediately for empty frame).
`define RF_TRI_PAYLOAD_PORTS(direction) \
    direction wire signed [`RF_COORD_WIDTH-1:0] tri_x0, tri_y0, tri_z0, \
    direction wire signed [`RF_COORD_WIDTH-1:0] tri_x1, tri_y1, tri_z1, \
    direction wire signed [`RF_COORD_WIDTH-1:0] tri_x2, tri_y2, tri_z2, \
    direction wire [`RF_MAT_WIDTH-1:0]          tri_material, \
    direction wire [`RF_ATTR_WIDTH-1:0]         tri_attr

`define RF_TRI_SOURCE_PORTS \
    output wire tri_valid, \
    input  wire tri_ready, \
    output wire tri_frame_done, \
    `RF_TRI_PAYLOAD_PORTS(output)

`define RF_TRI_SINK_PORTS \
    input  wire tri_valid, \
    output wire tri_ready, \
    input  wire tri_frame_done, \
    `RF_TRI_PAYLOAD_PORTS(input)

`endif
