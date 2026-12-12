// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// fetch.v — decoupled instruction fetch (FETCH_DECOUPLED=1)
// -----------------------------------------------------------------------------
// Fetch runs ahead of the pipeline one aligned word per request:
//
//   fetch-address register --(BTB lookup, bp_fa)--> next fetch address
//        |
//        +--> memory request  --(response, in order)--> word queue --> aligner --> IF
//
// * The request address comes from a register, except in the redirect cycle, where
//   the redirect target is sent directly (same as the legacy IF).
// * Memory data always goes into the queue first (no bypass): a 1-cycle synchronous
//   memory gives a 2-cycle fetch latency, but read data only drives a flop.
// * The BTB is looked up with the fetch address, so a correctly predicted taken branch
//   costs no bubble. Each request carries the prediction made for its word; the
//   aligner hands it to the instruction that covers the predicted half.
// * Requests are in order. On a redirect every request still in flight is marked
//   killed and its response is dropped. Issue is credit based: queue entries plus
//   requests in flight never exceed QDEPTH.
// * HANDSHAKE = 0: the memory accepts every request and answers in the next cycle
//   (the core's native BRAM port, used by all core-level testbenches).
//   HANDSHAKE = 1: req / gnt, then rvalid in order (cpu_m1b_top / SoC).
//
// Queue entry: { data, err, hi_v, tail, ptaken, pslot, plen32, ptarget[31:1] }.
//   hi_v = 0: the high half is past a predicted-taken 16-bit branch in slot 0.
//   tail = 1: the word was read only for the upper half of a 32-bit branch that
//            starts in slot 1 of the previous word (its high half is not on the path).
// The low half of the first word after a redirect to an odd half-word is never
// reached: the aligner starts at head_pc[1].
// =============================================================================

`include "def.vh"

module fetch #(
    parameter integer QDEPTH    = 4,   // queue entries (words), power of two, >= 2
    parameter integer HANDSHAKE = 0
) (
    input             clk,
    input             resetn,
    /* verilator lint_off UNUSEDSIGNAL */ // waiver: bit 0 of a PC is always 0
    input      [31:0] start_pc,

    // ---- Redirects ----
    input             redirect,          // pipeline redirect (MEM / WB): flush, fetch target now
    input      [31:0] redirect_pc,
    input             if_redirect,       // IF-stage redirect (RAS / refetch): flush, fetch next cycle
    input      [31:0] if_redirect_pc,
    /* verilator lint_on UNUSEDSIGNAL */
    input             if_redirect_nopred,// first lookup after this redirect ignores the BTB
    input             fetch_en,          // 0 = issue no new request (debug halt, WFI)
    input             consume,           // IF/EX takes the instruction at the queue head

    // ---- Memory port ----
    output            req,
    output     [31:0] addr,
    input             gnt,               // HANDSHAKE = 1 only
    input             rvalid,            // HANDSHAKE = 1 only
    input      [31:0] rdata,
    input             rerr,

    // ---- BTB lookup (combinational on lookup_word) ----
    output     [31:2] lookup_word,
    input             bp_taken,
    input             bp_slot,
    input             bp_len32,
    input      [31:1] bp_target,

    // ---- IF output ----
    output            out_valid,         // an instruction (or a bad span) is at the head
    output     [31:0] out_pc,
    output     [31:0] out_instr,         // 16-bit instruction in [15:0], upper half 0
    output            out_is16,
    output            out_err,           // a word this instruction uses came with a bus error
    output            out_err_hi,        // only the second half's word had the error
    output            out_pred_taken,
    output     [31:0] out_pred_target,
    output            out_bad_span,      // 32-bit instruction cut by a predicted jump: refetch
    output            idle               // m1b: no request in flight (safe to stop the clock)
);

    localparam integer QB = $clog2(QDEPTH);
    localparam [QB:0] ONE  = 1;
    localparam [QB:0] ZERO = 0;

    // ------------------------------------------------------------------------
    // Fetch-address state
    // ------------------------------------------------------------------------
    reg  [31:2] fa;            // next word to request
    reg         fa_skip;       // 1 = only the high half of that word is on the path
    reg         fa_nopred;     // 1 = do not use the BTB for that word
    reg         tail_pend;     // 1 = next request is the tail word of a spanning branch
    reg  [31:1] tail_target;   // where to go after the tail word

    // ------------------------------------------------------------------------
    // In-flight requests (in order) and queue
    // ------------------------------------------------------------------------
    reg  [QB:0] out_cnt;       // requests issued, response not yet received
    reg  [QB:0] q_cnt;         // queue entries
    reg  [QB:0] kill_cnt;      // the oldest kill_cnt in-flight responses are dropped

    // metadata of in-flight requests (same order as responses)
    reg         m_hi_v   [0:QDEPTH-1];
    reg         m_tail   [0:QDEPTH-1];
    reg         m_ptaken [0:QDEPTH-1];
    reg         m_pslot  [0:QDEPTH-1];
    reg         m_plen32 [0:QDEPTH-1];
    reg  [31:1] m_ptgt   [0:QDEPTH-1];
    reg  [QB-1:0] m_wr, m_rd;

    reg  [31:0] q_data   [0:QDEPTH-1];
    reg         q_err    [0:QDEPTH-1];
    reg         q_hi_v   [0:QDEPTH-1];
    reg         q_tail   [0:QDEPTH-1];
    reg         q_ptaken [0:QDEPTH-1];
    reg         q_pslot  [0:QDEPTH-1];
    reg         q_plen32 [0:QDEPTH-1];
    reg  [31:1] q_ptgt   [0:QDEPTH-1];
    reg  [QB-1:0] q_wr, q_rd;

    reg  [31:1] head_pc;
    reg         drop_tail;     // a span-predicted word was consumed before its tail arrived

`ifndef SYNTHESIS
    reg  [31:2] m_word [0:QDEPTH-1];   // simulation-only consistency check
    reg  [31:2] q_word [0:QDEPTH-1];
`endif

    // ------------------------------------------------------------------------
    // Issue
    // ------------------------------------------------------------------------
    wire        if_redir   = if_redirect && !redirect;   // the pipeline redirect has priority
    wire        flush      = redirect | if_redir;
    wire [31:2] cur_word   = redirect ? redirect_pc[31:2] : fa;
    wire        cur_skip   = redirect ? redirect_pc[1]    : fa_skip;
    wire        cur_nopred = redirect ? 1'b0              : fa_nopred;
    wire        cur_tail   = redirect ? 1'b0              : tail_pend;
    // after a redirect the queue is empty; killed requests still hold their credit
    // until their responses come back (their metadata slots are still in use)
    wire [QB+1:0] used     = redirect ? {1'b0, out_cnt} : (q_cnt + out_cnt);
    localparam [QB+1:0] QD = QDEPTH[QB+1:0];
    wire        credit     = (used < QD);
    // req does not depend on if_redirect (an IF-decode path): a request issued in an
    // IF-redirect cycle is simply killed
    assign req         = fetch_en && credit;
    assign idle        = (out_cnt == 0);
    wire        gnt_int    = (HANDSHAKE != 0) ? gnt : 1'b1;
    wire        issue      = req && gnt_int;
    assign addr        = {cur_word, 2'b00};
    assign lookup_word = cur_word;

    // a prediction for a half that is not on the path (slot 0 when entering at the
    // high half) is ignored; the tail word of a span carries no prediction
    wire        pred_ok  = bp_taken && !cur_nopred && !cur_tail && (bp_slot | !cur_skip);
    wire        pred_span= pred_ok && bp_slot && bp_len32;
    wire        new_hi_v = !(pred_ok && !bp_slot && !bp_len32);

    always @(posedge clk) begin
        if (!resetn) begin
            fa          <= start_pc[31:2];
            fa_skip     <= start_pc[1];
            fa_nopred   <= 1'b0;
            tail_pend   <= 1'b0;
            tail_target <= 31'h0;
        end else if (if_redir) begin
            fa          <= if_redirect_pc[31:2];
            fa_skip     <= if_redirect_pc[1];
            fa_nopred   <= if_redirect_nopred;
            tail_pend   <= 1'b0;
        end else if (issue) begin
            fa_nopred <= 1'b0;
            if (cur_tail) begin
                fa        <= tail_target[31:2];
                fa_skip   <= tail_target[1];
                tail_pend <= 1'b0;
            end else if (pred_span) begin
                fa          <= cur_word + 30'd1;
                fa_skip     <= 1'b0;
                tail_pend   <= 1'b1;
                tail_target <= bp_target;
            end else if (pred_ok) begin
                fa        <= bp_target[31:2];
                fa_skip   <= bp_target[1];
                tail_pend <= 1'b0;
            end else begin
                fa        <= cur_word + 30'd1;
                fa_skip   <= 1'b0;
                tail_pend <= 1'b0;
            end
        end else if (redirect) begin
            fa        <= redirect_pc[31:2];
            fa_skip   <= redirect_pc[1];
            fa_nopred <= 1'b0;
            tail_pend <= 1'b0;
        end
    end

    // ------------------------------------------------------------------------
    // Responses
    // ------------------------------------------------------------------------
    reg  issued_q;                      // HANDSHAKE = 0: response one cycle after issue
    always @(posedge clk) issued_q <= resetn && issue;
    wire rv       = (HANDSHAKE != 0) ? rvalid : issued_q;
    wire rv_kill  = (kill_cnt != 0);    // the response arriving now belongs to a killed request
    wire push     = rv && !rv_kill && !flush;

    // ------------------------------------------------------------------------
    // Aligner (queue head)
    // ------------------------------------------------------------------------
    wire [QB-1:0] r1    = q_rd + {{(QB-1){1'b0}}, 1'b1};
    wire        have0  = (q_cnt != 0);
    wire        have1  = (q_cnt > 1);
    wire        h      = head_pc[1];
    wire [31:0] e0     = q_data[q_rd];
    /* verilator lint_off UNUSEDSIGNAL */ // waiver: only the low half of the next word can complete an instruction
    wire [31:0] e1     = q_data[r1];
    /* verilator lint_on UNUSEDSIGNAL */
    wire [15:0] half0  = h ? e0[31:16] : e0[15:0];
`ifdef SYNTHESIS
    wire        is16   = (half0[1:0] != 2'b11);
`else
    // Simulation only: a prefetched word from uninitialised memory is X. Count an X
    // half as 16-bit so the aligner state (valid, pointers, head_pc) stays known; the
    // X instruction then enters EX like any wrong-path word and is flushed, as with
    // the legacy IF. Silicon never sees X, so synthesis uses the plain compare.
    wire        is16   = !(half0[1:0] === 2'b11);
`endif
    wire        need1  = !is16 && h;
    // the instruction would need the next word, but the word was followed by a
    // predicted jump that did not fetch it (stale span information): refetch
    wire        bad_span = have0 && need1 && q_ptaken[q_rd] && q_pslot[q_rd] && !q_plen32[q_rd];
    wire        p0     = q_ptaken[q_rd] && ((q_pslot[q_rd] == h) || (!is16 && !h && q_pslot[q_rd]));
    wire        p1     = need1 && q_ptaken[r1] && !q_pslot[r1];
    wire        ptaken = have0 && (p0 || (have1 && p1));
    wire [31:1] ptgt   = p0 ? q_ptgt[q_rd] : q_ptgt[r1];

    assign out_valid       = have0 && (bad_span || !need1 || have1);
    assign out_bad_span    = bad_span;
    assign out_pc          = {head_pc, 1'b0};
    assign out_is16        = is16;
    assign out_instr       = is16 ? {16'h0, half0} : (h ? {e1[15:0], e0[31:16]} : e0);
    assign out_err         = have0 && (q_err[q_rd] || (need1 && q_err[r1]));
    assign out_err_hi      = have0 && !q_err[q_rd] && need1 && q_err[r1];
    assign out_pred_taken  = ptaken;
    assign out_pred_target = {ptgt, 1'b0};

    wire take   = consume && out_valid && !bad_span && !flush;
    // entries released by this instruction
    wire tail1  = have1 && q_tail[r1];
    wire [1:0] npop = !take ? 2'd0 :
                      ptaken ? ((need1 || tail1) ? 2'd2 : 2'd1) :
                      (h || !is16) ? 2'd1 : 2'd0;
    // a span-predicted word consumed as taken before its tail word arrived
    wire drop_tail_set = take && ptaken && !need1 && !tail1 &&
                         q_ptaken[q_rd] && q_pslot[q_rd] && q_plen32[q_rd];

    // ------------------------------------------------------------------------
    // State update
    // ------------------------------------------------------------------------
    // the awaited tail: discard it. drop_tail_set also applies to a tail pushed in the same cycle
    // (the registered drop_tail is not set yet then): otherwise that stale tail word became the
    // first word of the jump target (C.J patched over a spanning JAL + FENCE.I; ERRATA-0031 in v1.x)
    wire drop_this = push && (drop_tail || drop_tail_set) && m_tail[m_rd];
    wire push_q    = push && !drop_this;

    integer k;
    always @(posedge clk) begin
        if (!resetn) begin
            out_cnt  <= 0;
            kill_cnt <= 0;
            q_cnt    <= 0;
            m_wr     <= 0;
            m_rd     <= 0;
            q_wr     <= 0;
            q_rd     <= 0;
            head_pc  <= start_pc[31:1];
            drop_tail<= 1'b0;
            for (k = 0; k < QDEPTH; k = k + 1) begin
                m_hi_v[k] <= 1'b0; m_tail[k] <= 1'b0; m_ptaken[k] <= 1'b0; m_pslot[k] <= 1'b0;
                m_plen32[k] <= 1'b0; m_ptgt[k] <= 31'h0;
                q_data[k] <= 32'h0; q_err[k] <= 1'b0; q_hi_v[k] <= 1'b0; q_tail[k] <= 1'b0;
                q_ptaken[k] <= 1'b0; q_pslot[k] <= 1'b0; q_plen32[k] <= 1'b0; q_ptgt[k] <= 31'h0;
            end
        end else begin
            // ---- in-flight bookkeeping ----
            if (issue) begin
                m_hi_v[m_wr]   <= cur_tail ? 1'b0 : new_hi_v;
                m_tail[m_wr]   <= cur_tail;
                m_ptaken[m_wr] <= pred_ok;
                m_pslot[m_wr]  <= bp_slot;
                m_plen32[m_wr] <= bp_len32;
                m_ptgt[m_wr]   <= bp_target;
                m_wr           <= m_wr + 1'b1;
            end
            if (rv) m_rd <= m_rd + 1'b1;
            out_cnt <= out_cnt + (issue ? ONE : ZERO) - (rv ? ONE : ZERO);
            // every request still in flight after this cycle is killed, except the
            // redirect target issued in a pipeline-redirect cycle
            if (redirect)
                kill_cnt <= out_cnt - (rv ? ONE : ZERO);
            else if (if_redir)
                kill_cnt <= out_cnt + (issue ? ONE : ZERO) - (rv ? ONE : ZERO);
            else if (rv && rv_kill)
                kill_cnt <= kill_cnt - ONE;

            // ---- queue ----
            if (flush) begin
                q_cnt     <= 0;
                q_rd      <= q_wr;
                drop_tail <= 1'b0;
                head_pc   <= redirect ? redirect_pc[31:1] : if_redirect_pc[31:1];
            end else begin
                if (push_q) begin
                    q_data[q_wr]   <= rdata;
                    q_err[q_wr]    <= rerr;
                    q_hi_v[q_wr]   <= m_hi_v[m_rd];
                    q_tail[q_wr]   <= m_tail[m_rd];
                    q_ptaken[q_wr] <= m_ptaken[m_rd];
                    q_pslot[q_wr]  <= m_pslot[m_rd];
                    q_plen32[q_wr] <= m_plen32[m_rd];
                    q_ptgt[q_wr]   <= m_ptgt[m_rd];
                    q_wr           <= q_wr + 1'b1;
                end
                q_rd  <= q_rd + npop[QB-1:0];
                q_cnt <= q_cnt + (push_q ? ONE : ZERO) - {{(QB-1){1'b0}}, npop};
                if (drop_this)          drop_tail <= 1'b0;
                else if (drop_tail_set) drop_tail <= 1'b1;
                if (take) head_pc <= ptaken ? ptgt : head_pc + (is16 ? 31'd1 : 31'd2);
            end
        end
    end

`ifndef SYNTHESIS
    // ---- simulation-only checks: the head word must be the word head_pc points into ----
    always @(posedge clk) begin
        if (resetn) begin
            if (issue)  m_word[m_wr] <= cur_word;
            if (push_q) q_word[q_wr] <= m_word[m_rd];
        end
    end
    always @(posedge clk) if (resetn && !flush && have0) begin
        if (q_word[q_rd] != head_pc[31:2])
            $error("fetch: head word %h does not hold head_pc %h", {q_word[q_rd], 2'b00}, {head_pc, 1'b0});
        if (h && !q_hi_v[q_rd])
            $error("fetch: head_pc %h points into a half that is not on the path", {head_pc, 1'b0});
        if (out_valid && need1 && have1 && !bad_span && q_word[r1] != head_pc[31:2] + 30'd1)
            $error("fetch: spanning instruction at %h but next entry is word %h", {head_pc, 1'b0}, {q_word[r1], 2'b00});
    end
    initial begin
        if (QDEPTH < 2 || (QDEPTH & (QDEPTH - 1)) != 0) begin
            $display("fetch: QDEPTH must be a power of two >= 2"); $finish;
        end
        // configuration banner: the decoupled fetch is in this build (checked by leanflow expect_markers)
        $display("M1A_FETCH_DECOUPLED QDEPTH=%0d HANDSHAKE=%0d %m", QDEPTH, HANDSHAKE);
    end
`endif

endmodule
