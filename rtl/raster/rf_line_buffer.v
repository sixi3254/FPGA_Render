`timescale 1ns/1ps
`include "rf_defs.vh"

// Double-buffered BRAM scanline color+Z buffer with 1-cycle RAW forwarding.
// Infers two 7-Series Block RAMs per strip (one active display bank, one build bank).
module rf_line_buffer #(
    parameter integer LINE_WIDTH     = 160,
    parameter integer RENDER_HEIGHT  = 480,
    parameter integer COLOR_WIDTH    = `RF_COLOR_RGB444,
    parameter integer DEPTH_MODE     = `RF_DEPTH_LESS,
    parameter [COLOR_WIDTH-1:0] BACKGROUND_COLOR = {COLOR_WIDTH{1'b0}}
) (
    input  wire clk,
    input  wire rst,
    input  wire cancel,
    input  wire line_start,
    output wire line_start_ready,
    input  wire [9:0] render_y,
    input  wire line_finish,
    output wire line_ready,
    output wire [9:0] ready_y,

    input  wire fragment_valid,
    output wire fragment_ready,
    input  wire [9:0] fragment_x, fragment_y,
    input  wire signed [`RF_COORD_WIDTH-1:0] fragment_depth,
    input  wire [COLOR_WIDTH-1:0]            fragment_color,

    input  wire line_tick,
    input  wire [9:0] display_y,
    input  wire display_read_enable,
    input  wire [9:0] display_read_x,
    output reg  display_read_valid,
    output wire [COLOR_WIDTH-1:0] display_color,
    output reg  line_overflow
);
    localparam DEPTH_WIDTH = `RF_COORD_WIDTH;
    localparam WORD_WIDTH  = 1 + DEPTH_WIDTH + COLOR_WIDTH;
    localparam ADDR_WIDTH  = (LINE_WIDTH > 1) ? $clog2(LINE_WIDTH) : 1;

    localparam [2:0]
        S_IDLE  = 3'd0,
        S_CLEAR = 3'd1,
        S_DRAW  = 3'd2,
        S_DRAIN = 3'd3,
        S_READY = 3'd4;

    reg [2:0] state;
    reg active_bank, active_valid;
    reg [9:0] active_y, build_y, clear_x;

    assign line_start_ready = !rst && !cancel && !line_tick && (state == S_IDLE);
    assign fragment_ready   = !rst && !cancel && !line_tick && (state == S_DRAW);
    assign line_ready       = !rst && !cancel && (state == S_READY);
    assign ready_y          = build_y;

    wire fragment_read   = fragment_valid && fragment_ready &&
                           (fragment_x < LINE_WIDTH) && (fragment_y == build_y);
    wire display_request = !rst && !line_tick && display_read_enable &&
                           (display_read_x < LINE_WIDTH) && (display_y < RENDER_HEIGHT);
    wire display_hit     = display_request && active_valid && (display_y == active_y);
    wire swap_bank       = line_ready && (build_y == display_y) && (display_y < RENDER_HEIGHT);

    reg pending_valid;
    reg [9:0] pending_x;
    reg signed [DEPTH_WIDTH-1:0] pending_depth;
    reg [COLOR_WIDTH-1:0] pending_color;

    wire [WORD_WIDTH-1:0] bank_read [0:1];
    wire [WORD_WIDTH-1:0] stored_word = active_bank ? bank_read[0] : bank_read[1];

    reg forwarded_valid;
    reg [9:0] forwarded_x;
    reg [WORD_WIDTH-1:0] forwarded_word;

    wire forward_hit = forwarded_valid && (forwarded_x == pending_x);
    wire [WORD_WIDTH-1:0] compare_word = forward_hit ? forwarded_word : stored_word;

    wire depth_write;
    wire signed [DEPTH_WIDTH-1:0] result_depth;
    wire [COLOR_WIDTH-1:0]        result_color;

    rf_depth_test #(
        .COLOR_WIDTH(COLOR_WIDTH),
        .DEPTH_MODE(DEPTH_MODE)
    ) u_depth_test (
        .candidate_depth(pending_depth),
        .stored_depth(compare_word[COLOR_WIDTH +: DEPTH_WIDTH]),
        .candidate_color(pending_color),
        .stored_color(compare_word[COLOR_WIDTH-1:0]),
        .candidate_valid(pending_valid),
        .stored_valid(compare_word[WORD_WIDTH-1]),
        .write_enable(depth_write),
        .result_depth(result_depth),
        .result_color(result_color)
    );

    wire commit_fragment = !rst && !cancel && !line_tick && depth_write;
    wire clear_write     = !rst && !cancel && !line_tick && (state == S_CLEAR);
    wire [9:0] write_x   = clear_write ? clear_x : pending_x;
    wire [WORD_WIDTH-1:0] write_word = clear_write ?
        {1'b0, {DEPTH_WIDTH{1'b0}}, BACKGROUND_COLOR} :
        {1'b1, result_depth, result_color};

    reg display_bank, display_hit_q;
    wire [WORD_WIDTH-1:0] display_word = display_bank ? bank_read[1] : bank_read[0];
    assign display_color = (display_read_valid && display_hit_q) ? display_word[COLOR_WIDTH-1:0] : BACKGROUND_COLOR;

    genvar b;
    generate
        for (b = 0; b < 2; b = b + 1) begin : g_bank
            (* ram_style = "block" *) reg [WORD_WIDTH-1:0] pixels [0:LINE_WIDTH-1];
            reg [WORD_WIDTH-1:0] read_word;

            wire is_active = (active_bank == b);
            wire read_en   = is_active ? display_hit : fragment_read;
            wire [ADDR_WIDTH-1:0] r_addr = is_active ? display_read_x[ADDR_WIDTH-1:0] : fragment_x[ADDR_WIDTH-1:0];
            wire [ADDR_WIDTH-1:0] w_addr = write_x[ADDR_WIDTH-1:0];

            assign bank_read[b] = read_word;

            always @(posedge clk) begin
                if (read_en)
                    read_word <= pixels[r_addr];
                if (!is_active && (clear_write || commit_fragment))
                    pixels[w_addr] <= write_word;
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (rst) begin
            state              <= S_IDLE;
            active_bank        <= 1'b0;
            active_valid       <= 1'b0;
            active_y           <= 10'd0;
            build_y            <= 10'd0;
            clear_x            <= 10'd0;
            pending_valid      <= 1'b0;
            forwarded_valid    <= 1'b0;
            display_read_valid <= 1'b0;
            display_hit_q      <= 1'b0;
            display_bank       <= 1'b0;
            line_overflow      <= 1'b0;
        end else begin
            display_read_valid <= display_request;
            display_hit_q      <= display_hit;
            display_bank       <= active_bank;
            line_overflow      <= 1'b0;

            pending_valid <= fragment_read;
            if (fragment_read) begin
                pending_x     <= fragment_x;
                pending_depth <= fragment_depth;
                pending_color <= fragment_color;
            end

            forwarded_valid <= commit_fragment;
            if (commit_fragment) begin
                forwarded_x    <= pending_x;
                forwarded_word <= write_word;
            end

            if (line_tick) begin
                pending_valid   <= 1'b0;
                forwarded_valid <= 1'b0;
                state           <= S_IDLE;
                active_valid    <= swap_bank;
                if (swap_bank) begin
                    active_bank <= ~active_bank;
                    active_y    <= build_y;
                end else if (display_y < RENDER_HEIGHT) begin
                    line_overflow <= 1'b1;
                end
            end else if (cancel) begin
                state           <= S_IDLE;
                pending_valid   <= 1'b0;
                forwarded_valid <= 1'b0;
            end else begin
                case (state)
                    S_IDLE: if (line_start && render_y < RENDER_HEIGHT) begin
                        build_y <= render_y;
                        clear_x <= 10'd0;
                        state   <= S_CLEAR;
                    end
                    S_CLEAR: begin
                        clear_x <= clear_x + 10'd1;
                        if (clear_x == LINE_WIDTH - 1)
                            state <= S_DRAW;
                    end
                    S_DRAW:  if (line_finish) state <= S_DRAIN;
                    S_DRAIN: if (!pending_valid) state <= S_READY;
                    default: begin end
                endcase
            end
        end
    end
endmodule
