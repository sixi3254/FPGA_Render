`timescale 1ns/1ps
`include "rf_defs.vh"

// Generic Dual-Clock Asynchronous BRAM Row-FIFO Scanout Bridge.
// Decouples render_clk (e.g., 100 MHz) from pixel_clk (25 / 40 / 65 / 74.25 / 108 MHz)
// using Gray-coded FIFO pointers and an 8-slot BRAM row buffer.
//
// Features:
//   - Arbitrary render resolution (up to 1008x1024) mapped to any display timing.
//   - Independent 1x or 2x integer scaling in X and Y with automatic centering
//     or explicit viewport offset (VIEWPORT_X0, VIEWPORT_Y0).
//   - Non-tearing row admission: rows are admitted only in horizontal blanking
//     before their first physical scanline copy.
//   - Generic sideband metadata mailbox (META_WORDS x COLOR_WIDTH bits) transferred
//     in spare columns of row 0 for atomic frame-synchronized HUD/UI updates.
module rf_scanout_bridge #(
    parameter integer RENDER_WIDTH   = 640,
    parameter integer RENDER_HEIGHT  = 480,
    parameter integer DISP_H_ACTIVE  = 1280,
    parameter integer DISP_V_ACTIVE  = 1024,
    parameter integer DISP_H_TOTAL   = 1688,
    parameter integer DISP_V_TOTAL   = 1066,
    parameter integer SCALE_X        = 2,
    parameter integer SCALE_Y        = 2,
    parameter integer VIEWPORT_X0    = -1,   // -1 = auto-center horizontally
    parameter integer VIEWPORT_Y0    = -1,   // -1 = auto-center vertically
    parameter integer COLOR_WIDTH    = `RF_COLOR_RGB444,
    parameter integer SLOT_BITS      = 3,    // 2^SLOT_BITS row FIFO entries (default 8)
    parameter integer PREP_CYCLES    = 45000,
    parameter integer SOURCE_H_BLANK = 128,
    parameter integer META_WORDS     = 4,
    parameter [COLOR_WIDTH-1:0] BORDER_COLOR = {COLOR_WIDTH{1'b0}}
) (
    // Render clock domain
    input  wire                          render_clk,
    input  wire                          render_rst,
    output reg  [9:0]                    source_x,
    output reg  [9:0]                    source_y,
    output wire                          source_ce,
    output wire                          source_active,
    output wire                          frame_tick,
    output wire                          frame_boundary,
    output wire                          line_tick,
    input  wire [COLOR_WIDTH-1:0]        source_color,
    input  wire                          source_valid,
    input  wire                          next_line_ready,
    input  wire [META_WORDS*COLOR_WIDTH-1:0] source_meta,

    // Pixel clock domain
    input  wire                          pixel_clk,
    input  wire                          pixel_rst,
    input  wire [11:0]                   disp_x,
    input  wire [11:0]                   disp_y,
    output wire [COLOR_WIDTH-1:0]        pixel_color,
    output wire                          pixel_scene_valid,
    output reg  [META_WORDS*COLOR_WIDTH-1:0] display_meta,
    output reg                           display_ready
);
    localparam integer VP_W   = RENDER_WIDTH * SCALE_X;
    localparam integer VP_H   = RENDER_HEIGHT * SCALE_Y;
    localparam integer EFF_X0 = (VIEWPORT_X0 >= 0) ? VIEWPORT_X0 : ((DISP_H_ACTIVE - VP_W) / 2);
    localparam integer EFF_Y0 = (VIEWPORT_Y0 >= 0) ? VIEWPORT_Y0 : ((DISP_V_ACTIVE - VP_H) / 2);
    localparam integer EFF_X1 = EFF_X0 + VP_W;
    localparam integer EFF_Y1 = EFF_Y0 + VP_H;

    localparam [9:0] SOURCE_H_LAST = RENDER_WIDTH + SOURCE_H_BLANK - 1;
    localparam PTR_BITS = SLOT_BITS + 1;

    // ------------------------------------------------------------------------
    // 1. Frame request toggle CDC (pixel_clk -> render_clk)
    // ------------------------------------------------------------------------
    reg frame_request;
    (* ASYNC_REG = "TRUE" *) reg [1:0] request_sync;
    reg source_epoch, frame_tick_q;

    always @(posedge pixel_clk) begin
        if (pixel_rst)
            frame_request <= 1'b0;
        else if (disp_x == 12'd0 && disp_y == DISP_V_ACTIVE[11:0])
            frame_request <= !frame_request;
    end

    always @(posedge render_clk) begin
        if (render_rst) begin
            request_sync <= 2'b00;
            frame_tick_q <= 1'b0;
        end else begin
            request_sync <= {request_sync[0], frame_request};
            frame_tick_q <= !frame_tick_q && (request_sync[1] != source_epoch);
        end
    end

    assign frame_tick = frame_tick_q;

    // ------------------------------------------------------------------------
    // 2. Gray-coded Async Row-FIFO Pointers
    // ------------------------------------------------------------------------
    reg [PTR_BITS-1:0] write_ptr, write_gray, read_ptr, read_gray;
    (* ASYNC_REG = "TRUE" *) reg [PTR_BITS-1:0] read_meta,  read_sync;
    (* ASYNC_REG = "TRUE" *) reg [PTR_BITS-1:0] write_meta, write_sync;

    wire [PTR_BITS-1:0] write_next = write_ptr + 1'b1;
    wire [PTR_BITS-1:0] read_next  = read_ptr + 1'b1;

    wire full  = (write_gray == {~read_sync[PTR_BITS-1:PTR_BITS-2], read_sync[PTR_BITS-3:0]});
    wire empty = (read_gray  == write_sync);

    wire [SLOT_BITS-1:0] write_slot = write_ptr[SLOT_BITS-1:0];
    wire [SLOT_BITS-1:0] read_slot  = read_ptr[SLOT_BITS-1:0];

    // ------------------------------------------------------------------------
    // 3. Render-Domain Logical Scan & Push FSM
    // ------------------------------------------------------------------------
    reg [19:0] prep_remaining;
    reg        publishing;
    reg [1:0]  phase;
    reg        next_line_ready_q;

    wire scanning = (source_y < RENDER_HEIGHT) &&
                    (source_x != 10'd0 || !full) &&
                    (source_x != SOURCE_H_LAST || next_line_ready_q);

    assign frame_boundary = !render_rst && !frame_tick && publishing;
    assign source_ce      = frame_boundary || (!render_rst && !frame_tick && scanning && (&phase));
    assign source_active  = (source_x < RENDER_WIDTH) && (source_y < RENDER_HEIGHT);
    assign line_tick      = !render_rst && !frame_tick && scanning && (&phase) &&
                            (source_x == SOURCE_H_LAST) && (source_y < RENDER_HEIGHT);

    wire push = line_tick;

    always @(posedge render_clk) begin
        if (render_rst) begin
            write_ptr         <= 0;
            write_gray        <= 0;
            read_meta         <= 0;
            read_sync         <= 0;
            source_epoch      <= 1'b0;
            prep_remaining    <= 20'd0;
            publishing        <= 1'b0;
            phase             <= 2'd0;
            source_x          <= 10'd0;
            source_y          <= RENDER_HEIGHT[9:0];
            next_line_ready_q <= 1'b0;
        end else begin
            next_line_ready_q <= next_line_ready;
            read_meta         <= read_gray;
            read_sync         <= read_meta;

            if (frame_tick) begin
                source_epoch   <= request_sync[1];
                prep_remaining <= PREP_CYCLES[19:0];
                publishing     <= (PREP_CYCLES == 0);
                phase          <= 2'd0;
                source_x       <= (PREP_CYCLES == 0) ? SOURCE_H_LAST : 10'd0;
                source_y       <= RENDER_HEIGHT[9:0];
            end else if (prep_remaining != 20'd0) begin
                prep_remaining <= prep_remaining - 20'd1;
                if (prep_remaining == 20'd1) begin
                    publishing <= 1'b1;
                    source_x   <= SOURCE_H_LAST;
                    source_y   <= RENDER_HEIGHT[9:0];
                end
            end else if (publishing) begin
                publishing <= 1'b0;
                source_x   <= 10'd0;
                source_y   <= 10'd0;
            end else if (scanning) begin
                phase <= phase + 2'd1;
                if (&phase) begin
                    if (source_x == SOURCE_H_LAST) begin
                        source_x   <= 10'd0;
                        source_y   <= source_y + 10'd1;
                        write_ptr  <= write_next;
                        write_gray <= write_next ^ (write_next >> 1);
                    end else begin
                        source_x <= source_x + 10'd1;
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // 4. Dual-Clock Row Pixel BRAM & Distributed Row Tag Table
    // ------------------------------------------------------------------------
    (* ram_style = "block" *)       reg [COLOR_WIDTH-1:0] row_pixels [0:(1 << (SLOT_BITS + 10)) - 1];
    (* ram_style = "distributed" *) reg [10:0]            row_tags   [0:(1 << SLOT_BITS) - 1];

    wire [9:0] meta_idx = source_x - RENDER_WIDTH[9:0];
    wire write_meta_word = (source_y == 10'd0) &&
                           (source_x >= RENDER_WIDTH) &&
                           (source_x < RENDER_WIDTH + META_WORDS);

    reg [COLOR_WIDTH-1:0] meta_word_sel;
    integer mw;
    always @* begin
        meta_word_sel = {COLOR_WIDTH{1'b0}};
        for (mw = 0; mw < META_WORDS; mw = mw + 1) begin
            if (meta_idx == mw[9:0])
                meta_word_sel = source_meta[mw*COLOR_WIDTH +: COLOR_WIDTH];
        end
    end

    always @(posedge render_clk) begin
        if (source_ce && (source_active || write_meta_word))
            row_pixels[{write_slot, source_x}] <= write_meta_word ? meta_word_sel :
                                                  source_valid    ? source_color  :
                                                                    {COLOR_WIDTH{1'b0}};
        if (push)
            row_tags[write_slot] <= {source_epoch, source_y};
    end

    // ------------------------------------------------------------------------
    // 5. Pixel-Domain Viewport Scaling, Mailbox Readout & Pop Logic
    // ------------------------------------------------------------------------
    wire [10:0] head_tag     = row_tags[read_slot];
    wire        head_epoch   = head_tag[10];
    wire [9:0]  head_row_y   = head_tag[9:0];
    wire        head_current = !empty && (head_epoch == frame_request);

    wire in_vp_y = (disp_y >= EFF_Y0) && (disp_y < EFF_Y1);
    wire in_vp_x = (disp_x >= EFF_X0) && (disp_x < EFF_X1);
    wire in_vp   = in_vp_y && in_vp_x;

    wire [11:0] vp_rel_y = disp_y - EFF_Y0[11:0];
    wire [11:0] vp_rel_x = disp_x - EFF_X0[11:0];
    wire [9:0]  cur_log_y = (SCALE_Y == 2) ? vp_rel_y[10:1] : vp_rel_y[9:0];
    wire [9:0]  cur_log_x = (SCALE_X == 2) ? vp_rel_x[10:1] : vp_rel_x[9:0];
    wire        is_last_y_copy = (SCALE_Y == 1) ? 1'b1 : vp_rel_y[0];

    wire [11:0] next_phys_y     = (disp_y == DISP_V_TOTAL - 1) ? 12'd0 : (disp_y + 12'd1);
    wire        next_in_vp_y    = (next_phys_y >= EFF_Y0) && (next_phys_y < EFF_Y1);
    wire [11:0] next_vp_rel_y   = next_phys_y - EFF_Y0[11:0];
    wire        next_first_copy = (SCALE_Y == 1) ? 1'b1 : !next_vp_rel_y[0];
    wire [9:0]  next_log_y      = (SCALE_Y == 2) ? next_vp_rel_y[10:1] : next_vp_rel_y[9:0];

    reg row_latched;
    wire past_vp = (disp_y >= EFF_Y1) && (disp_y < DISP_V_ACTIVE);
    wire drop    = !empty && (!head_current ||
                              (in_vp_y && (head_row_y < cur_log_y)) ||
                              past_vp);
    wire pop     = drop || (row_latched && in_vp_y && is_last_y_copy && (disp_x == EFF_X1 - 1));

    // Mailbox readout during the last line of vertical blanking (disp_y == DISP_V_TOTAL - 1)
    localparam [11:0] MB_START_X = DISP_H_TOTAL - 12'd24;
    reg [META_WORDS*COLOR_WIDTH-1:0] pending_meta;
    reg mailbox_ready;
    reg [COLOR_WIDTH-1:0] color1, color2, color3, color4;
    reg [3:0] visible_pipe;

    wire [11:0] mb_offset   = disp_x - MB_START_X;
    wire        mailbox_rd  = (disp_y == DISP_V_TOTAL - 1) &&
                              (disp_x >= MB_START_X) &&
                              (disp_x < MB_START_X + META_WORDS) &&
                              mailbox_ready;
    wire        scene_rd    = in_vp && row_latched;
    wire [9:0]  read_col_x  = mailbox_rd ? (RENDER_WIDTH[9:0] + mb_offset[9:0]) : cur_log_x;

    integer mi;
    always @(posedge pixel_clk) begin
        if (pixel_rst) begin
            read_ptr      <= 0;
            read_gray     <= 0;
            write_meta    <= 0;
            write_sync    <= 0;
            display_meta  <= {(META_WORDS*COLOR_WIDTH){1'b0}};
            pending_meta  <= {(META_WORDS*COLOR_WIDTH){1'b0}};
            mailbox_ready <= 1'b0;
            display_ready <= 1'b0;
            row_latched   <= 1'b0;
            visible_pipe  <= 4'd0;
        end else begin
            write_meta <= write_gray;
            write_sync <= write_meta;

            if (pop) begin
                read_ptr  <= read_next;
                read_gray <= read_next ^ (read_next >> 1);
            end

            // Atomic metadata mailbox capture from row 0 at end of VBlank
            if (disp_y == DISP_V_TOTAL - 1) begin
                if (disp_x == MB_START_X - 12'd1)
                    mailbox_ready <= head_current && (head_row_y == 10'd0);

                for (mi = 0; mi < META_WORDS; mi = mi + 1) begin
                    if (disp_x == MB_START_X + mi[11:0] + 12'd1)
                        pending_meta[mi*COLOR_WIDTH +: COLOR_WIDTH] <= color1;
                end

                if (disp_x == DISP_H_TOTAL - 1) begin
                    display_ready <= mailbox_ready;
                    if (mailbox_ready)
                        display_meta <= pending_meta;
                end
            end

            // Admit row strictly in horizontal blanking before its first physical line
            if (disp_x == DISP_H_TOTAL - 1) begin
                if (next_in_vp_y && next_first_copy)
                    row_latched <= head_current && (head_row_y == next_log_y);
                else if (!next_in_vp_y)
                    row_latched <= 1'b0;
            end

            visible_pipe <= {visible_pipe[2:0], in_vp && row_latched};
        end

        // 4-stage pixel pipeline matching PIPE_DELAY = 4
        if (scene_rd || mailbox_rd)
            color1 <= row_pixels[{read_slot, read_col_x}];
        color2 <= color1;
        color3 <= color2;
        color4 <= color3;
    end

    assign pixel_scene_valid = display_ready && visible_pipe[3];
    assign pixel_color       = pixel_scene_valid ? color4 : BORDER_COLOR;
endmodule
