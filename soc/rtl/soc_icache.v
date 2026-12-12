// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// soc_icache.v -- instruction cache for the execute-in-place (XIP) flash window
// -----------------------------------------------------------------------------
// SoC v2.0. Sits on the fetch path between the memory fast path (slow-path side)
// and axil_bridge. Only fetches inside the XIP window are cached; every other
// fetch, and every XIP fetch while the cache is off, is passed to the bridge
// unchanged (single-word AXI read).
//
// Organisation: 2-way set associative, 32-byte line (8 words), BYTES total
// (default 16 KB = 256 sets). Synchronous-read data and tag memories
// (soc_icache_ram, one per way), valid bit in the tag word, one LRU bit per set.
//
// Fetch handshake (same as the direct memory attach, cpu_m1b_top SYNC_ACK):
//   c_ack   : address accepted in this cycle, the word is on c_rdata in the NEXT
//             cycle and is used by the core directly (no wait state).
//   c_ready : word is on c_rdata in this cycle (wait-state path).
// The tag memory is synchronous, so a full lookup cannot answer in the address
// cycle. A fetch is acknowledged without a wait only when its line is
//   * in the line memo: MEMO registered {line address, way} pairs of lines known
//     to be in the cache (entered by a lookup hit, a refill, or the next-line
//     look-ahead), or
//   * in the fill buffer: the 8 words of the line fetched last from the flash.
// Any other hit takes one wait state (tag lookup) and enters the memo.
// DIRECT = 0 (safety configuration): no acknowledge is given and the memo is not used; every
// hit does the full tag lookup with the parity check before the word is handed over (one wait
// state). Fill-buffer words are parity checked as well.
//
// Refill: one AXI4 INCR burst of 8 words from the line start (never WRAP, one
// burst outstanding, RREADY held high). Words are usable from the fill buffer
// as soon as they arrive. The line is not allocated if any beat reports an
// error or arrives while xip_dmode_i is high (direct-command mode: the flash
// controller answers with zero words, which the core takes as illegal
// instructions), or if an invalidation is requested meanwhile.
//
// Invalidation (reset, inv_i, xip_inv_i, en_i change): the memo and the fill
// buffer are dropped at once and a sweep clears one set per cycle; the cache is
// off (fetches pass to the bridge) until the sweep ends. The tag memory needs no
// initial value.
//
// A refill beat with an error response outside the direct-command mode (flash line check
// failed in the controller, or a bus error) is replaced by a zero word, the line is not
// allocated, rerr_o is set and safety_o pulses.
//
// Parity (PARITY = 1): one bit per data byte, one bit per tag word. The memory address is
// folded into the stored parity, so a read from a wrong row is detected as well.
//   * found by a tag lookup: the access is treated as a miss, the affected way
//     is refilled, ev_perr_o pulses. A second error on the same line in a row
//     sets fault_o: the cache turns itself off until clr_i.
//   * found on an acknowledged (DIRECT) word: the core has already taken the
//     word, so this cannot be repaired. err_late_o is set, the cache is
//     invalidated; a second one before clr_i sets fault_o.
// HSR: HSR-XIP-01 (parity, repair before use when DIRECT = 0), HSR-XIP-02 (safety_o),
// HSR-XIP-03 (cache side: a line the controller rejected is never allocated or executed).
// safety_o pulses for every error that was not repaired (late parity error, fault_o being set,
// refill error); the SoC ORs it into the safety request.
// A fetch bus error on a refill is reported by the SoC monitor with the line address.
// =============================================================================
`default_nettype none
module soc_icache_ram #(
    parameter integer AW = 8,
    parameter integer DW = 32
) (
    input  wire          clk,
    input  wire          en,
    input  wire          we,
    input  wire [AW-1:0] addr,
    input  wire [DW-1:0] wdata,
    output reg  [DW-1:0] rdata
);
    reg [DW-1:0] mem [0:(1<<AW)-1];
    always @(posedge clk) if (en) begin
        if (we) mem[addr] <= wdata;
        else    rdata     <= mem[addr];
    end
`ifdef ICACHE_RAM_RANDOM
    integer i;
    initial begin
        for (i = 0; i < (1<<AW); i = i + 1) mem[i] = {$urandom, $urandom};
        rdata = {$urandom, $urandom};
    end
`endif
endmodule

module soc_icache #(
    parameter [31:0]  XIP_BASE  = 32'h3000_0000,
    parameter [31:0]  XIP_MASK  = 32'hFF00_0000,
    parameter integer XIP_AW    = 24,        // address bits inside the window (must match XIP_MASK)
    parameter integer BYTES     = 16384,     // cache size, power of two, >= 128
    parameter integer MEMO      = 8,         // line memo entries, >= 1
    parameter         DIRECT    = 1,         // 1 = acknowledge memo / fill-buffer hits (no wait state)
    parameter         PARITY    = 1,
    parameter         NEXT_LINE = 1          // 1 = look the next line up ahead of a sequential crossing
) (
    input  wire        clk,
    input  wire        rst_n,

    // ---- control / status ----
    input  wire        en_i,          // cache enable
    input  wire        inv_i,         // pulse: invalidate everything
    input  wire        clr_i,         // pulse: clear err_late_o / fault_o
    input  wire        xip_dmode_i,   // flash controller is in direct-command mode
    input  wire        xip_inv_i,     // pulse from the flash controller: flash content / mapping changed
    output wire        busy_o,        // invalidation pending or sweeping (cache is off)
    output wire        ev_miss_o,     // pulse: refill started
    output wire        ev_perr_o,     // pulse: parity error repaired by a refill
    output wire        err_late_o,    // sticky: parity error on a word the core had already taken
    output wire        fault_o,       // sticky: repeated parity error, cache has turned itself off
    output wire        rerr_o,        // sticky: a refill beat came back with an error response
    output wire        safety_o,      // pulse: an error that could not be repaired
    output wire        irq_o,

    // ---- fetch port (from the core, through the fast path's slow side) ----
    input  wire        c_req,
    input  wire [31:0] c_addr,
    output wire        c_ready,
    output wire [31:0] c_rdata,
    output wire        c_ack,

    // ---- uncached fetches: native bus to axil_bridge (address shared with c_addr) ----
    output wire        p_req,
    input  wire        p_ready,
    input  wire [31:0] p_rdata,

    // ---- AXI4-Lite fetch master of axil_bridge (merged into m_*) ----
    input  wire        l_arvalid,
    output wire        l_arready,
    input  wire [31:0] l_araddr,
    input  wire [ 2:0] l_arprot,
    output wire        l_rvalid,
    input  wire        l_rready,
    output wire [31:0] l_rdata,
    output wire [ 1:0] l_rresp,

    // ---- AXI4 read master towards the interconnect (fetch master port) ----
    output wire        m_arvalid,
    input  wire        m_arready,
    output wire [31:0] m_araddr,
    output wire [ 7:0] m_arlen,
    output wire [ 2:0] m_arprot,
    input  wire        m_rvalid,
    output wire        m_rready,
    input  wire [31:0] m_rdata,
    input  wire [ 1:0] m_rresp,
    input  wire        m_rlast
);
    localparam integer SETS = BYTES / 64;                 // 2 ways x 32 bytes
    localparam integer SW   = $clog2(SETS);
    localparam integer LNW  = XIP_AW - 5;                 // line address width
    localparam integer TW   = LNW - SW;
    localparam integer DDW  = (PARITY != 0) ? 36 : 32;
    localparam integer TDW  = TW + 1 + ((PARITY != 0) ? 1 : 0);
    localparam integer MPW  = (MEMO > 1) ? $clog2(MEMO) : 1;
    localparam         DIR  = (DIRECT != 0);
    localparam         PAR  = (PARITY != 0);
    localparam [2:0] S_IDLE = 3'd0, S_LOOK = 3'd2, S_EVICT = 3'd3, S_AR = 3'd4, S_FILL = 3'd5;

    function [3:0] par4(input [31:0] d);
        par4 = {^d[31:24], ^d[23:16], ^d[15:8], ^d[7:0]};
    endfunction

    // ------------------------------------------------------------------ fetch address
    wire             x_hit  = (c_addr & XIP_MASK) == XIP_BASE;
    wire [LNW-1:0]   c_line = c_addr[XIP_AW-1:5];
    wire [SW-1:0]    c_set  = c_addr[5+SW-1:5];
    wire [TW-1:0]    c_tag  = c_addr[XIP_AW-1:5+SW];
    wire [2:0]       c_word = c_addr[4:2];

    // ------------------------------------------------------------------ state
    reg [2:0]        state;
    reg              route_p;                  // an uncached fetch is waiting on the bridge
    reg              clr_busy, inv_pend, en_q, perr_late_q;
    reg [SW-1:0]     clr_cnt;
    reg              fault, err_late, rerr;
    reg [MEMO-1:0]     mm_v, mm_way;
    reg [MEMO*LNW-1:0] mm_line;
    reg [MPW-1:0]      mm_ptr;
    reg [SETS-1:0]   lru;                      // way to replace next
    reg [LNW-1:0]    f_line;                   // line being / last refilled (= fill buffer line)
    reg              f_way;
    reg [2:0]        f_cnt;
    reg              fb_v, fb_bad, need;
    reg [7:0]        fb_wv;
    reg [255:0]      fbuf;
    reg [2:0]        need_w;
    reg              aq_mm, aq_fb, aq_way;     // a word was accepted last cycle
    reg [31:0]       fb_q, fb_par;
    reg              aq_ap;                    // address parity of the acknowledged read
    reg              nl_pend, nl_chk, nl_done_v;
    reg [LNW-1:0]    nl_line, nl_done;
    reg              rerr_f;                   // an error beat was already reported for this refill
    reg              pl_v;                     // last parity error (lookup path) was on pl_line
    reg [LNW-1:0]    pl_line;

    wire [SW-1:0]    f_set = f_line[SW-1:0];
    wire [TW-1:0]    f_tag = f_line[LNW-1:SW];

    wire trig = inv_i | xip_inv_i | (en_i ^ en_q) | perr_late_q;
    wire on   = en_i & ~xip_dmode_i & ~clr_busy & ~inv_pend & ~fault & ~trig;
    assign busy_o = clr_busy | inv_pend;

    // ------------------------------------------------------------------ line memo
    wire [MEMO-1:0] mm_m;
    genvar g;
    generate for (g = 0; g < MEMO; g = g + 1) begin : g_memo
        assign mm_m[g] = mm_v[g] && (mm_line[g*LNW +: LNW] == c_line);
    end endgenerate
    wire memo_hit = |mm_m;
    wire memo_way = |(mm_m & mm_way);

    // ------------------------------------------------------------------ fill buffer
    wire [31:0] fb_word = fbuf[c_word*32 +: 32];
    wire        fb_raw  = fb_v && (f_line == c_line) && fb_wv[c_word] &&
                          ((on && !fb_bad) || (need && c_word == need_w));
    // DIRECT = 0: the buffer word is parity checked before it is handed over
    wire        fb_pbad = PAR && !DIR && (|(par4(fb_word) ^ fb_par[c_word*4 +: 4]));
    wire        fb_m    = fb_raw && !fb_pbad;

    // ------------------------------------------------------------------ request decode
    wire idle     = (state == S_IDLE);
    wire idle_req = idle && c_req && x_hit && !route_p;
    wire acc_fb   = c_req && x_hit && !route_p && (idle || state == S_FILL) && fb_m;
    wire acc_mm   = DIR && idle_req && on && memo_hit && !fb_m;
    wire fb_perr  = c_req && x_hit && !route_p && (idle || state == S_FILL) && fb_raw && fb_pbad;
    wire nl_rd    = (NEXT_LINE != 0) && nl_pend && idle && on;
    wire lk_start = idle_req && on && !(DIR && memo_hit) && !fb_raw && !nl_pend;
    wire pass_1st = idle && c_req && !route_p && !(x_hit && fb_raw) && (!x_hit || !on);
    assign p_req  = c_req && (route_p || pass_1st);

    // ------------------------------------------------------------------ memories
    wire [TDW-1:0] tq [0:1];
    wire [DDW-1:0] dq [0:1];
    wire           fill_beat = (state == S_FILL) && m_rvalid;
    wire           fill_last = fill_beat && (f_cnt == 3'd7);
    wire           beat_bad  = m_rresp[1] | xip_dmode_i;
    wire           beat_err  = fill_beat && m_rresp[1] && !xip_dmode_i;          // refill error
    wire [31:0]    beat_data = m_rresp[1] ? 32'h0 : m_rdata;
    wire           fill_good = fill_last && !fb_bad && !beat_bad && !trig && !inv_pend;
    wire [TW:0]    tw_word   = fill_last ? {1'b1, f_tag} : {(TW+1){1'b0}};
    wire [SW-1:0]  t_addr = clr_busy ? clr_cnt :
                            (state == S_EVICT || state == S_FILL) ? f_set :
                            nl_pend ? nl_line[SW-1:0] : c_set;
    wire [SW+2:0]  d_addr = (state == S_FILL) ? {f_set, f_cnt} : {c_set, c_word};
    wire [TDW-1:0] t_wdata;
    wire [DDW-1:0] d_wdata;
    generate if (PAR) begin : g_par
        assign t_wdata = {(^tw_word) ^ (^t_addr), tw_word};
        assign d_wdata = {par4(beat_data) ^ {3'b000, ^d_addr}, beat_data};
    end else begin : g_nopar
        assign t_wdata = tw_word;
        assign d_wdata = beat_data;
    end endgenerate
    wire [1:0]     t_en, t_we, d_en, d_we;
    generate for (g = 0; g < 2; g = g + 1) begin : g_way
        wire mine = (f_way == g);
        assign t_we[g] = clr_busy | ((state == S_EVICT || fill_good) && mine);
        assign t_en[g] = t_we[g] | lk_start | nl_rd;
        assign d_we[g] = fill_beat && mine;
        assign d_en[g] = d_we[g] | (idle_req && on && !(DIR && memo_hit && memo_way != g));
        soc_icache_ram #(.AW(SW), .DW(TDW)) u_tag (
            .clk(clk), .en(t_en[g]), .we(t_we[g]), .addr(t_addr), .wdata(t_wdata), .rdata(tq[g]));
        soc_icache_ram #(.AW(SW+3), .DW(DDW)) u_data (
            .clk(clk), .en(d_en[g]), .we(d_we[g]), .addr(d_addr), .wdata(d_wdata), .rdata(dq[g]));
    end endgenerate

    // ------------------------------------------------------------------ lookup result
    wire [TW-1:0] x_tag = nl_chk ? nl_line[LNW-1:SW] : c_tag;
    wire [1:0]    tv, tpb, th, dpb;
    wire          t_ap = nl_chk ? (^nl_line[SW-1:0]) : (^c_set);                 // address the tags were read at
    wire          d_ap = (DIR && aq_mm) ? aq_ap : (^{c_set, c_word});
    generate for (g = 0; g < 2; g = g + 1) begin : g_cmp
        assign tv[g]  = tq[g][TW];
        assign tpb[g] = PAR ? ((^tq[g]) ^ t_ap) : 1'b0;
        assign th[g]  = tv[g] && !tpb[g] && (tq[g][TW-1:0] == x_tag);
        assign dpb[g] = PAR ? (|(par4(dq[g][31:0]) ^ dq[g][DDW-1 -: 4] ^ {3'b000, d_ap})) : 1'b0;
    end endgenerate
    wire hit    = |th;
    wire hit_w  = !th[0];
    wire d_bad  = hit && dpb[hit_w];
    wire lk_off = trig | inv_pend;                              // invalidation: drop the lookup
    wire lk_ok  = (state == S_LOOK) && !lk_off && hit && !d_bad;
    wire lk_mis = (state == S_LOOK) && !lk_off && !(hit && !d_bad);
    wire lk_per = lk_mis && (d_bad || tpb[0] || tpb[1]);
    wire lk_vic = d_bad ? hit_w : tpb[0] ? 1'b0 : tpb[1] ? 1'b1 : !tv[0] ? 1'b0 : !tv[1] ? 1'b1 : lru[c_set];
    // DIRECT = 1: the acknowledged word is on c_rdata now; an error can only be reported
    wire perr_late = DIR && aq_mm && dpb[aq_way];
    wire nl_hit = nl_chk && hit;

    // ------------------------------------------------------------------ fetch response
    assign c_ack   = DIR && (acc_mm || acc_fb);
    assign c_ready = lk_ok || (!DIR && acc_fb) || (p_req && p_ready);
    assign c_rdata = (DIR && aq_mm)     ? dq[aq_way][31:0] :
                     (DIR && aq_fb)     ? fb_q :
                     (state == S_LOOK)  ? dq[hit_w][31:0] :
                     (!DIR && acc_fb)   ? fb_word : p_rdata;

    // ------------------------------------------------------------------ AXI
    wire in_ar   = (state == S_AR);
    wire in_fill = (state == S_FILL);
    assign m_arvalid = in_ar | l_arvalid;
    assign m_araddr  = in_ar ? (XIP_BASE | {{(32-XIP_AW){1'b0}}, f_line, 5'b0}) : l_araddr;
    assign m_arlen   = in_ar ? 8'd7 : 8'd0;
    assign m_arprot  = in_ar ? 3'b100 : l_arprot;
    assign m_rready  = in_fill | l_rready;
    assign l_arready = m_arready & ~in_ar;
    assign l_rvalid  = m_rvalid & ~in_fill;
    assign l_rdata   = m_rdata;
    assign l_rresp   = m_rresp;

    wire   fault_set  = (lk_per && pl_v && pl_line == c_line) || (perr_late && err_late);
    assign ev_miss_o  = lk_mis;
    assign ev_perr_o  = lk_per | fb_perr;
    assign rerr_o     = rerr;
    assign safety_o   = perr_late | (fault_set & ~fault) | (beat_err & ~rerr_f);
    assign err_late_o = err_late;
    assign fault_o    = fault;
    assign irq_o      = err_late | fault | rerr;

    // ------------------------------------------------------------------ memo update
    wire             ins_v    = lk_ok | nl_hit | fill_good;
    wire [LNW-1:0]   ins_line = fill_good ? f_line : nl_chk ? nl_line : c_line;
    wire             ins_way  = fill_good ? f_way : hit_w;
    wire [MEMO-1:0]  ins_m;
    generate for (g = 0; g < MEMO; g = g + 1) begin : g_ins
        assign ins_m[g] = mm_v[g] && (mm_line[g*LNW +: LNW] == ins_line);
    end endgenerate

    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE; route_p <= 1'b0;
            clr_busy <= 1'b1; clr_cnt <= {SW{1'b0}}; inv_pend <= 1'b0; en_q <= 1'b0; perr_late_q <= 1'b0;
            fault <= 1'b0; err_late <= 1'b0; rerr <= 1'b0; rerr_f <= 1'b0; fb_par <= 32'h0; aq_ap <= 1'b0;
            mm_v <= {MEMO{1'b0}}; mm_way <= {MEMO{1'b0}}; mm_line <= {(MEMO*LNW){1'b0}}; mm_ptr <= {MPW{1'b0}};
            lru <= {SETS{1'b0}};
            f_line <= {LNW{1'b0}}; f_way <= 1'b0; f_cnt <= 3'd0;
            fb_v <= 1'b0; fb_bad <= 1'b0; need <= 1'b0; fb_wv <= 8'h00; fbuf <= 256'h0; need_w <= 3'd0;
            aq_mm <= 1'b0; aq_fb <= 1'b0; aq_way <= 1'b0; fb_q <= 32'h0;
            nl_pend <= 1'b0; nl_chk <= 1'b0; nl_done_v <= 1'b0; nl_line <= {LNW{1'b0}}; nl_done <= {LNW{1'b0}};
            pl_v <= 1'b0; pl_line <= {LNW{1'b0}};
        end else begin
            en_q        <= en_i;
            perr_late_q <= perr_late;
            route_p     <= p_req && !p_ready;
            aq_mm       <= acc_mm;
            aq_fb       <= acc_fb;
            if (acc_mm) begin aq_way <= memo_way; aq_ap <= ^{c_set, c_word}; end
            if (acc_fb) fb_q   <= fb_word;

            // ---- memo: insert (round robin, no duplicates) ----
            if (ins_v && !(|ins_m)) begin
                mm_v[mm_ptr] <= 1'b1; mm_way[mm_ptr] <= ins_way; mm_line[mm_ptr*LNW +: LNW] <= ins_line;
                mm_ptr <= (mm_ptr == MEMO-1) ? {MPW{1'b0}} : mm_ptr + 1'b1;
            end
            // ---- LRU ----
            if (lk_ok)           lru[c_set] <= !hit_w;
            else if (acc_mm)     lru[c_set] <= !memo_way;
            else if (fill_good)  lru[f_set] <= !f_way;

            // ---- next-line look-ahead ----
            nl_chk <= nl_rd;
            if (nl_pend) nl_pend <= 1'b0;                          // one chance: this cycle or never
            if ((NEXT_LINE != 0) && acc_mm && !nl_pend && !(nl_done_v && nl_done == c_line)) begin
                nl_pend <= 1'b1; nl_line <= c_line + 1'b1; nl_done <= c_line; nl_done_v <= 1'b1;
            end

            // ---- fill buffer bookkeeping ----
            if (acc_fb && need && c_word == need_w) need <= 1'b0;
            if (fb_perr) begin fb_v <= 1'b0; need <= 1'b0; end       // drop the buffer: the fetch goes through a lookup
            if (fb_bad && !need && idle) fb_v <= 1'b0;

            // ---- parity bookkeeping ----
            if (lk_per) begin
                if (pl_v && pl_line == c_line) fault <= 1'b1;
                pl_v <= 1'b1; pl_line <= c_line;
            end else if (lk_ok && pl_v && pl_line == c_line) pl_v <= 1'b0;
            if (perr_late) begin
                if (err_late) fault <= 1'b1;
                err_late <= 1'b1;
            end
            if (beat_err) begin rerr <= 1'b1; rerr_f <= 1'b1; end
            if (clr_i) begin err_late <= 1'b0; fault <= 1'b0; pl_v <= 1'b0; rerr <= 1'b0; end

            // ---- main state machine ----
            case (state)
            S_IDLE: begin
                if (lk_start) state <= S_LOOK;
            end
            S_LOOK: begin
                if (lk_mis) begin
                    state <= S_EVICT; f_line <= c_line; f_way <= lk_vic; need <= 1'b1; need_w <= c_word; fb_v <= 1'b0;
                end else state <= S_IDLE;
            end
            S_EVICT: begin                                          // victim tag is written invalid in this cycle
                for (k = 0; k < MEMO; k = k + 1)
                    if (mm_line[k*LNW +: SW] == f_set && mm_way[k] == f_way) mm_v[k] <= 1'b0;
                fb_wv <= 8'h00; fb_bad <= 1'b0; f_cnt <= 3'd0; rerr_f <= 1'b0;
                state <= S_AR;
            end
            S_AR: if (m_arready) state <= S_FILL;
            S_FILL: if (m_rvalid) begin
                fbuf[f_cnt*32 +: 32] <= beat_data; fb_par[f_cnt*4 +: 4] <= par4(beat_data); fb_wv[f_cnt] <= 1'b1; fb_v <= 1'b1;
                if (beat_bad) fb_bad <= 1'b1;
                f_cnt <= f_cnt + 3'd1;
                if (f_cnt == 3'd7) state <= S_IDLE;
            end
            default: state <= S_IDLE;
            endcase

            // ---- invalidation (wins over everything above) ----
            if (trig) begin
                inv_pend <= 1'b1;
                mm_v <= {MEMO{1'b0}};
                fb_bad <= 1'b1;                                     // buffer may only serve the word being waited for
                nl_pend <= 1'b0; nl_chk <= 1'b0; nl_done_v <= 1'b0;
            end else if (inv_pend && idle && !clr_busy) begin
                inv_pend <= 1'b0; clr_busy <= 1'b1; clr_cnt <= {SW{1'b0}};
            end
            if (clr_busy) begin
                clr_cnt <= clr_cnt + 1'b1;
                if (clr_cnt == SETS-1) clr_busy <= 1'b0;
            end
        end
    end

`ifndef SYNTHESIS
    // simulation checks
    always @(posedge clk) if (rst_n) begin
        if ((mm_m & (mm_m - 1'b1)) != 0) begin $display("ICACHE_CHECK duplicate memo entry at %0t", $time); $finish; end
        if ((lk_ok + nl_hit + fill_good) > 1) begin $display("ICACHE_CHECK two memo inserts at %0t", $time); $finish; end
        if (c_ack && c_ready) begin $display("ICACHE_CHECK ack with ready at %0t", $time); $finish; end
        if (!idle && (l_arvalid || (l_rvalid && l_rready))) begin $display("ICACHE_CHECK bridge active during a refill at %0t", $time); $finish; end
        if (fill_beat && (m_rlast != (f_cnt == 3'd7))) begin $display("ICACHE_CHECK RLAST does not match the beat count at %0t", $time); $finish; end
    end
`endif
endmodule
`default_nettype wire
