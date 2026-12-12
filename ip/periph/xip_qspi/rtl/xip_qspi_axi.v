// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// xip_qspi_axi.v -- AXI4 read-only memory port of xip_qspi
//
//   * one burst at a time; FIXED / INCR / WRAP, ARLEN 0..255, any ARSIZE<=2.
//     Every beat is a word request to the sequencer (flash word address =
//     XOFS + ARADDR[AW-1:0]); a beat that does not follow the previous one
//     makes the sequencer re-address (correct, slower).
//   * whether a burst is answered from the flash or with an immediate error
//     is decided when AR is accepted: direct mode requested/active or XIP
//     disabled -> error burst. Instruction fetch (ARPROT[2]) gets OKAY + the
//     ILLEGAL_INSN word unless CTRL.FETCH_ERR=1; data reads get SLVERR.
//     An accepted flash burst always completes with len+1 beats.
//   * writes are accepted and answered with SLVERR.
// ---------------------------------------------------------------------------
`default_nettype none

module xip_qspi_axi #(
    parameter integer IDW          = 4,
    parameter integer AW           = 24,          // XIP window = 2^AW bytes
    parameter [31:0]  ILLEGAL_INSN = 32'h0000_0000,
    parameter         LINE_CRC     = 0                // 1: line integrity check hardware present
) (
    input  wire            clk,
    input  wire            rst_n,
    // AXI4 read
    input  wire [IDW-1:0]  s_axi_arid,
    input  wire [31:0]     s_axi_araddr,
    input  wire [7:0]      s_axi_arlen,
    input  wire [2:0]      s_axi_arsize,
    input  wire [1:0]      s_axi_arburst,
    input  wire [2:0]      s_axi_arprot,
    input  wire            s_axi_arvalid,
    output wire            s_axi_arready,
    output wire [IDW-1:0]  s_axi_rid,
    output wire [31:0]     s_axi_rdata,
    output wire [1:0]      s_axi_rresp,
    output wire            s_axi_rlast,
    output wire            s_axi_rvalid,
    input  wire            s_axi_rready,
    // AXI4 write (rejected)
    input  wire [IDW-1:0]  s_axi_awid,
    input  wire            s_axi_awvalid,
    output wire            s_axi_awready,
    input  wire            s_axi_wlast,
    input  wire            s_axi_wvalid,
    output wire            s_axi_wready,
    output wire [IDW-1:0]  s_axi_bid,
    output wire [1:0]      s_axi_bresp,
    output wire            s_axi_bvalid,
    input  wire            s_axi_bready,
    // control
    input  wire            err_now,               // answer new bursts with an error
    input  wire            block_ar,              // configuration change pending
    input  wire            fetch_err,
    input  wire [19:0]     ofs,                   // XOFS[31:12]
    output wire            fe_idle,
    output reg             derr_set,
    // line integrity (LINE_CRC)
    input  wire            crc_en,                // CTRL.CRC_EN (applied)
    input  wire            lb_flush,              // direct mode / config change: drop the line buffer
    output reg             crc_err_set,           // line failed twice
    output reg             crc_retry_ok,          // line passed on the re-read
    output reg  [31:0]     crc_eaddr,
    // sequencer
    output wire            wreq_valid,
    output wire [29:0]     wreq_addr,
    output wire            wreq_first,            // request is the first beat of a burst
    input  wire            wreq_ready,
    input  wire            rf_valid,
    input  wire [31:0]     rf_data,
    output wire            rf_pop
);

    // ---------------------------------------------------------------- read
    reg            act, berr, binstr;
    reg [IDW-1:0]  bid;
    reg [31:0]     baddr;                          // address of the next beat to request
    reg [7:0]      blen;
    reg [2:0]      bsize;
    reg [1:0]      bburst;
    reg [8:0]      iss;                            // beats requested
    reg [7:0]      rcv;                            // beats returned

    wire ar_hs = s_axi_arvalid && s_axi_arready;
    wire r_hs  = s_axi_rvalid && s_axi_rready;
    assign s_axi_arready = !act && (err_now || !block_ar);
    assign fe_idle       = !act;

    // next beat address (AXI4 A3.4.1)
    wire [31:0] incr  = 32'd1 << bsize;
    wire [31:0] a0    = baddr & ~(incr - 32'd1);
    wire [31:0] wmask = (({24'h0, blen} + 32'd1) << bsize) - 32'd1;
    wire [31:0] nbeat = (bburst == 2'b00) ? baddr :
                        (bburst == 2'b10) ? ((a0 & ~wmask) | ((a0 + incr) & wmask)) :
                                            (a0 + incr);

    wire [31:0] amask = (32'd1 << AW) - 32'd1;
    wire [31:0] fbyte = {ofs, 12'h000} + (baddr & amask);

    // ------------------------------------------------ line integrity (LINE_CRC)
    // HSR: HSR-XIP-03 (ASIL B R4)
    // Window line L (32 B) lives in a 36-byte flash record at XOFS + 36*L:
    // 8 data words + CRC-32C (reflected, init/xorout FFFFFFFF) over the line
    // index word {0, ARADDR[AW-1:5]} followed by the 32 data bytes, stored
    // little-endian. The record is read and checked before any beat of the
    // line is returned; a failing record is re-read once, a second failure
    // answers every beat of that line with SLVERR (rdata 0).
    localparam integer LW = AW - 5;                  // line index bits
    function [31:0] crc32c_w;
        input [31:0] c;
        input [31:0] d;
        integer i;
        reg [31:0] x;
        begin
            x = c ^ d;
            for (i = 0; i < 32; i = i + 1) x = x[0] ? ((x >> 1) ^ 32'h82F6_3B78) : (x >> 1);
            crc32c_w = x;
        end
    endfunction

    wire            cm = (LINE_CRC != 0) && crc_en;  // integrity mode
    wire [LW-1:0]   bline = baddr[AW-1:5];
    reg             lb_valid, fetching, retry, bad;
    reg [LW-1:0]    lb_line;
    reg [31:0]      lb_data [0:7];
    reg [3:0]       f_iss, f_rcv;
    reg [31:0]      f_crc;
    wire            lb_hit  = lb_valid && (lb_line == bline);
    wire            bad_hit = bad && (lb_line == bline);
    wire [31:0]     rec     = {ofs, 12'h000} + {bline, 5'b00000} + {bline, 2'b00} + {26'h0, f_iss, 2'b00};
    wire [31:0]     crc0    = crc32c_w(32'hFFFF_FFFF, {{(32-LW){1'b0}}, bline});
    wire            c_pop   = cm && fetching && rf_valid;
    wire            c_last  = (f_rcv == 4'd8);
    wire            c_ok    = ((f_crc ^ 32'hFFFF_FFFF) == rf_data);
    wire            c_start = cm && act && !berr && !lb_hit && !bad_hit && !fetching;

    assign wreq_addr  = cm ? rec[31:2] : fbyte[31:2];
    assign wreq_valid = cm ? (act && !berr && fetching && (f_iss < 4'd9))
                           : (act && !berr && (iss <= {1'b0, blen}));
    assign wreq_first = cm ? (f_iss == 4'd0) : (iss == 9'h0);

    wire c_rvalid = lb_hit || bad_hit;
    assign s_axi_rvalid = act && (berr || (cm ? c_rvalid : rf_valid));
    assign s_axi_rid    = bid;
    assign s_axi_rlast  = (rcv == blen);
    assign s_axi_rdata  = berr ? ((binstr && !fetch_err) ? ILLEGAL_INSN : 32'h0) :
                          cm   ? (lb_hit ? lb_data[baddr[4:2]] : 32'h0) : rf_data;
    assign s_axi_rresp  = berr ? ((binstr && !fetch_err) ? 2'b00 : 2'b10) :
                          (cm && !lb_hit) ? 2'b10 : 2'b00;
    assign rf_pop       = cm ? c_pop : (r_hs && !berr);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            act <= 1'b0; berr <= 1'b0; binstr <= 1'b0; bid <= {IDW{1'b0}};
            baddr <= 32'h0; blen <= 8'h0; bsize <= 3'd0; bburst <= 2'b00;
            iss <= 9'h0; rcv <= 8'h0; derr_set <= 1'b0;
        end else begin
            derr_set <= 1'b0;
            if (ar_hs) begin
                act <= 1'b1; berr <= err_now; binstr <= s_axi_arprot[2]; bid <= s_axi_arid;
                baddr <= s_axi_araddr; blen <= s_axi_arlen;
                bsize <= (s_axi_arsize > 3'd2) ? 3'd2 : s_axi_arsize; bburst <= s_axi_arburst;
                iss <= 9'h0; rcv <= 8'h0; derr_set <= err_now;
            end else begin
                if (!cm && wreq_valid && wreq_ready) begin
                    iss <= iss + 9'd1; baddr <= nbeat;
                end
                if (r_hs) begin
                    rcv <= rcv + 8'd1;
                    if (cm) baddr <= nbeat;               // integrity mode: baddr = beat being served
                    if (s_axi_rlast) act <= 1'b0;
                end
            end
        end
    end

    integer li;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lb_valid <= 1'b0; fetching <= 1'b0; retry <= 1'b0; bad <= 1'b0;
            lb_line <= {LW{1'b0}}; f_iss <= 4'd0; f_rcv <= 4'd0; f_crc <= 32'h0;
            for (li = 0; li < 8; li = li + 1) lb_data[li] <= 32'h0;
            crc_err_set <= 1'b0; crc_retry_ok <= 1'b0; crc_eaddr <= 32'h0;
        end else begin                                // inert when LINE_CRC=0 (cm is constant 0)
            crc_err_set <= 1'b0; crc_retry_ok <= 1'b0;
            if ((lb_flush && (!act || berr)) || !cm) lb_valid <= 1'b0;   // never in the middle of a flash burst
            if (ar_hs) bad <= 1'b0;
            if (c_start) begin
                fetching <= 1'b1; lb_valid <= 1'b0; bad <= 1'b0; lb_line <= bline;
                f_iss <= 4'd0; f_rcv <= 4'd0; f_crc <= crc0; retry <= 1'b0;
            end
            if (wreq_valid && wreq_ready && cm) f_iss <= f_iss + 4'd1;
            if (c_pop) begin
                if (!c_last) begin
                    lb_data[f_rcv[2:0]] <= rf_data;
                    f_crc <= crc32c_w(f_crc, rf_data);
                    f_rcv <= f_rcv + 4'd1;
                end else if (c_ok) begin
                    fetching <= 1'b0; lb_valid <= 1'b1; retry <= 1'b0;
                    crc_retry_ok <= retry;
                end else if (!retry) begin                // re-read the record once
                    retry <= 1'b1; f_iss <= 4'd0; f_rcv <= 4'd0; f_crc <= crc0;
                end else begin
                    fetching <= 1'b0; retry <= 1'b0; bad <= 1'b1;
                    crc_err_set <= 1'b1; crc_eaddr <= {{(32-AW){1'b0}}, bline, 5'b00000};
                end
            end
        end
    end

    // ---------------------------------------------------------------- write
    localparam [1:0] W_IDLE = 2'd0, W_DATA = 2'd1, W_RESP = 2'd2;
    reg [1:0]     wst;
    reg [IDW-1:0] wid;
    assign s_axi_awready = (wst == W_IDLE);
    assign s_axi_wready  = (wst == W_DATA);
    assign s_axi_bvalid  = (wst == W_RESP);
    assign s_axi_bid     = wid;
    assign s_axi_bresp   = 2'b10;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wst <= W_IDLE; wid <= {IDW{1'b0}};
        end else begin
            case (wst)
                W_IDLE: if (s_axi_awvalid) begin wst <= W_DATA; wid <= s_axi_awid; end
                W_DATA: if (s_axi_wvalid && s_axi_wlast) wst <= W_RESP;
                W_RESP: if (s_axi_bready) wst <= W_IDLE;
                default: wst <= W_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
