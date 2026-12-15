`timescale 1ns/1ps
`include "rf_defs.vh"

// Parameterized multi-standard video timing & pin-register generator.
// Supports VGA 640x480, SVGA 800x600, XGA 1024x768, HD 1280x720, SXGA 1280x1024,
// and custom panel timings. Delays HSYNC/VSYNC/DE by PIPE_DELAY clocks so output
// pins align identically with pixel-domain bridge/overlay pipelines.
module rf_video_timing #(
    parameter integer VIDEO_MODE    = `RF_VIDEO_SXGA_1280X1024,
    parameter integer COLOR_WIDTH   = `RF_COLOR_RGB444,
    parameter integer PIPE_DELAY    = 4,
    parameter integer CUSTOM_TIMING = 0,
    parameter integer C_H_ACTIVE    = 640,
    parameter integer C_H_FP        = 16,
    parameter integer C_H_SYNC      = 96,
    parameter integer C_H_BP        = 48,
    parameter integer C_H_POL       = 0,
    parameter integer C_V_ACTIVE    = 480,
    parameter integer C_V_FP        = 10,
    parameter integer C_V_SYNC      = 2,
    parameter integer C_V_BP        = 33,
    parameter integer C_V_POL       = 0
) (
    input  wire                   pixel_clk,
    input  wire                   pixel_rst,
    input  wire [COLOR_WIDTH-1:0] pixel_color,
    output reg  [11:0]            x,
    output reg  [11:0]            y,
    output wire                   active_raw,
    output wire                   vblank_start,
    output reg                    hsync,
    output reg                    vsync,
    output reg                    de,
    output reg  [COLOR_WIDTH-1:0] video_color
);
    localparam integer H_ACTIVE = CUSTOM_TIMING ? C_H_ACTIVE :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 640  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 800  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 1024 : 1280;

    localparam integer H_FP = CUSTOM_TIMING ? C_H_FP :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 16  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 40  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 24  :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 110 : 48;

    localparam integer H_SYNC = CUSTOM_TIMING ? C_H_SYNC :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 96  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 128 :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 136 :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 40  : 112;

    localparam integer H_BP = CUSTOM_TIMING ? C_H_BP :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 48  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 88  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 160 :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 220 : 248;

    localparam integer H_POL = CUSTOM_TIMING ? C_H_POL :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480 || VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 0 : 1;

    localparam integer V_ACTIVE = CUSTOM_TIMING ? C_V_ACTIVE :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 480  :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 600  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 768  :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 720  : 1024;

    localparam integer V_FP = CUSTOM_TIMING ? C_V_FP :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 10 :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 1  :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 3  :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 5  : 1;

    localparam integer V_SYNC = CUSTOM_TIMING ? C_V_SYNC :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 2 :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 4 :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 6 :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 5 : 3;

    localparam integer V_BP = CUSTOM_TIMING ? C_V_BP :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480)  ? 33 :
        (VIDEO_MODE == `RF_VIDEO_SVGA_800X600) ? 23 :
        (VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 29 :
        (VIDEO_MODE == `RF_VIDEO_HD_1280X720)  ? 20 : 38;

    localparam integer V_POL = CUSTOM_TIMING ? C_V_POL :
        (VIDEO_MODE == `RF_VIDEO_VGA_640X480 || VIDEO_MODE == `RF_VIDEO_XGA_1024X768) ? 0 : 1;

    localparam [11:0] H_TOTAL = H_ACTIVE + H_FP + H_SYNC + H_BP;
    localparam [11:0] V_TOTAL = V_ACTIVE + V_FP + V_SYNC + V_BP;
    localparam [11:0] H_LAST  = H_TOTAL - 12'd1;
    localparam [11:0] V_LAST  = V_TOTAL - 12'd1;

    localparam integer HS_START = H_ACTIVE + H_FP;
    localparam integer HS_END   = H_ACTIVE + H_FP + H_SYNC;
    localparam integer VS_START = V_ACTIVE + V_FP;
    localparam integer VS_END   = V_ACTIVE + V_FP + V_SYNC;

    wire hs_raw = ((x >= HS_START) && (x < HS_END)) ? H_POL[0] : ~H_POL[0];
    wire vs_raw = ((y >= VS_START) && (y < VS_END)) ? V_POL[0] : ~V_POL[0];
    assign active_raw   = (x < H_ACTIVE) && (y < V_ACTIVE);
    assign vblank_start = (x == 12'd0) && (y == V_ACTIVE[11:0]);

    reg [PIPE_DELAY-1:0] hs_pipe, vs_pipe, de_pipe;

    always @(posedge pixel_clk) begin
        if (pixel_rst) begin
            // Start at the beginning of vertical blanking so frame 0 has full prep time.
            x           <= 12'd0;
            y           <= V_ACTIVE[11:0];
            hs_pipe     <= {PIPE_DELAY{~H_POL[0]}};
            vs_pipe     <= {PIPE_DELAY{~V_POL[0]}};
            de_pipe     <= {PIPE_DELAY{1'b0}};
            hsync       <= ~H_POL[0];
            vsync       <= ~V_POL[0];
            de          <= 1'b0;
            video_color <= {COLOR_WIDTH{1'b0}};
        end else begin
            if (x == H_LAST) begin
                x <= 12'd0;
                y <= (y == V_LAST) ? 12'd0 : (y + 12'd1);
            end else begin
                x <= x + 12'd1;
            end

            if (PIPE_DELAY > 1) begin
                hs_pipe <= {hs_pipe[PIPE_DELAY-2:0], hs_raw};
                vs_pipe <= {vs_pipe[PIPE_DELAY-2:0], vs_raw};
                de_pipe <= {de_pipe[PIPE_DELAY-2:0], active_raw};
            end else begin
                hs_pipe <= hs_raw;
                vs_pipe <= vs_raw;
                de_pipe <= active_raw;
            end

            hsync       <= hs_pipe[PIPE_DELAY-1];
            vsync       <= vs_pipe[PIPE_DELAY-1];
            de          <= de_pipe[PIPE_DELAY-1];
            video_color <= de_pipe[PIPE_DELAY-1] ? pixel_color : {COLOR_WIDTH{1'b0}};
        end
    end
endmodule
