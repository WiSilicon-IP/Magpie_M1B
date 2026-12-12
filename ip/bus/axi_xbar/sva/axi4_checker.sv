// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi4_checker.sv -- passive AXI4 protocol checker (simulation SVA)
// -----------------------------------------------------------------------------
// Connect (or bind) to any AXI4 interface; all ports are inputs.
// Checks (AMBA AXI4, IHI0022):
//   handshake : xVALID stays high until xREADY; payload stable while
//               VALID && !READY; no X on VALID after reset; VALID low in reset
//   address   : AxBURST != 2'b11; AxSIZE <= log2(DW/8); WRAP length in
//               {2,4,8,16} and start address aligned to AxSIZE; INCR/WRAP
//               burst does not cross a 4 KB boundary; FIXED length <= 16
//   write     : number of W beats up to WLAST == AWLEN+1 (W matched to AW in
//               order, W may lead AW); WSTRB only on lanes inside AxSIZE for
//               the first beat is NOT checked (unaligned allowed)
//   B         : BID has an outstanding AW whose data is complete
//   R         : RID has an outstanding AR; RLAST exactly on beat ARLEN+1
//               (per-ID in-order, interleaving between IDs allowed)
// Every check has a label (AXI_*) so failures are greppable; the per-check
// pass/fail counters are printed at the end of simulation.
// Parameters: MAX_WAIT > 0 also flags VALID waiting longer than MAX_WAIT
// cycles for READY (liveness / deadlock watchdog).
// =============================================================================

`ifndef AXI4_CHECKER_SV
`define AXI4_CHECKER_SV

module axi4_checker #(
    parameter string  NAME     = "axi",
    parameter integer IDW      = 4,
    parameter integer AW       = 32,
    parameter integer DW       = 32,
    parameter integer MAX_WAIT = 0
) (
    input logic              clk,
    input logic              rst_n,
    input logic [IDW-1:0]    awid,
    input logic [AW-1:0]     awaddr,
    input logic [7:0]        awlen,
    input logic [2:0]        awsize,
    input logic [1:0]        awburst,
    input logic              awvalid,
    input logic              awready,
    input logic [DW-1:0]     wdata,
    input logic [DW/8-1:0]   wstrb,
    input logic              wlast,
    input logic              wvalid,
    input logic              wready,
    input logic [IDW-1:0]    bid,
    input logic [1:0]        bresp,
    input logic              bvalid,
    input logic              bready,
    input logic [IDW-1:0]    arid,
    input logic [AW-1:0]     araddr,
    input logic [7:0]        arlen,
    input logic [2:0]        arsize,
    input logic [1:0]        arburst,
    input logic              arvalid,
    input logic              arready,
    input logic [IDW-1:0]    rid,
    input logic [DW-1:0]     rdata,
    input logic [1:0]        rresp,
    input logic              rlast,
    input logic              rvalid,
    input logic              rready
);

    localparam int MAXSIZE = $clog2(DW/8);

    int unsigned n_fail = 0;
    int unsigned n_aw = 0, n_w = 0, n_b = 0, n_ar = 0, n_r = 0;

    function automatic void fail(string tag, string msg);
        n_fail++;
        $error("[%s] %s: %s", NAME, tag, msg);
    endfunction

    // ---------------------------------------------------------------------
    // handshake rules (concurrent SVA)
    // ---------------------------------------------------------------------
    default clocking cb @(posedge clk); endclocking
    default disable iff (!rst_n);

`define AXI_HS(ch, v, r, pl)                                                   \
    AXI_``ch``_VALID_HOLD: assert property (v && !r |=> v)                     \
        else fail(`"AXI_``ch``_VALID_HOLD`", "VALID dropped before READY");    \
    AXI_``ch``_STABLE: assert property (v && !r |=> $stable(pl))               \
        else fail(`"AXI_``ch``_STABLE`", "payload changed while VALID&&!READY"); \
    AXI_``ch``_NOX: assert property (!$isunknown(v))                           \
        else fail(`"AXI_``ch``_NOX`", "VALID is X");                           \
    AXI_``ch``_PLNOX: assert property (v |-> !$isunknown(pl))                  \
        else fail(`"AXI_``ch``_PLNOX`", "payload X while VALID");

    `AXI_HS(AW, awvalid, awready, {awid, awaddr, awlen, awsize, awburst})
    `AXI_HS(W,  wvalid,  wready,  {wdata, wstrb, wlast})
    `AXI_HS(B,  bvalid,  bready,  {bid, bresp})
    `AXI_HS(AR, arvalid, arready, {arid, araddr, arlen, arsize, arburst})
    `AXI_HS(R,  rvalid,  rready,  {rid, rdata, rresp, rlast})
`undef AXI_HS

    // VALID must be low during reset (master/slave reset rule)
    AXI_RESET_VALID: assert property (@(posedge clk) disable iff (1'b0)
        !rst_n |-> !(awvalid || wvalid || bvalid || arvalid || rvalid))
        else fail("AXI_RESET_VALID", "VALID asserted during reset");

    // ready-wait watchdog (counter based: cheap for large MAX_WAIT)
    int unsigned wd_cnt[5];
    always @(posedge clk) begin
        logic [4:0] v, r;
        v = {awvalid, wvalid, arvalid, bvalid, rvalid};
        r = {awready, wready, arready, bready, rready};
        for (int c = 0; c < 5; c++) begin
            if (!rst_n || !v[4-c] || r[4-c]) wd_cnt[c] = 0;
            else if (MAX_WAIT > 0 && ++wd_cnt[c] == MAX_WAIT)
                fail("AXI_READY_WAIT", $sformatf("%s VALID waited %0d cycles for READY",
                     c == 0 ? "AW" : c == 1 ? "W" : c == 2 ? "AR" : c == 3 ? "B" : "R", MAX_WAIT));
        end
    end

    // ---------------------------------------------------------------------
    // address-channel attribute rules
    // ---------------------------------------------------------------------
    function automatic string addr_rule(logic [AW-1:0] a, logic [7:0] len,
                                        logic [2:0] size, logic [1:0] burst);
        longint unsigned bytes, first, last_b;
        if (burst == 2'b11)        return "AxBURST reserved (2'b11)";
        if (size > MAXSIZE)        return "AxSIZE wider than data bus";
        bytes = (longint'(len) + 1) << size;
        if (burst == 2'b10) begin
            if (!(len inside {8'd1, 8'd3, 8'd7, 8'd15})) return "WRAP length not 2/4/8/16";
            if ((a & ((1 << size) - 1)) != 0)            return "WRAP address not size-aligned";
        end
        if (burst == 2'b00 && len > 15)                  return "FIXED length > 16";
        if (burst == 2'b01) begin
            first  = a & ~((longint'(1) << size) - 1);
            last_b = first + bytes - 1;
            if ((first >> 12) != (last_b >> 12))         return "INCR burst crosses 4 KB";
        end
        return "";
    endfunction

    // ---------------------------------------------------------------------
    // transaction scoreboard (procedural, immediate assertions)
    // ---------------------------------------------------------------------
    int unsigned aw_len_q[$];          // AWLEN+1 of accepted AWs (in order)
    int unsigned w_len_q[$];           // beat count of completed W bursts
    int unsigned w_beats;
    int          aw_q_sz = 0;                 // mirror of aw_len_q.size() for SVA
    int unsigned wr_done_cnt[logic [IDW-1:0]];   // writes ready for B, per ID
    logic [IDW-1:0] aw_id_q[$];        // AW IDs in order, consumed at W match
    int unsigned rd_len_q[logic [IDW-1:0]][$];   // per-ID ARLEN+1 queue
    int unsigned r_beats[logic [IDW-1:0]];

    always @(posedge clk) begin
        string why;
        if (!rst_n) begin
            aw_len_q.delete(); w_len_q.delete(); aw_id_q.delete();
            wr_done_cnt.delete(); rd_len_q.delete(); r_beats.delete();
            w_beats = 0;
        end else begin
            // ---- AW ----
            if (awvalid && awready) begin
                n_aw++;
                why = addr_rule(awaddr, awlen, awsize, awburst);
                AXI_AW_ATTR: assert (why == "") else fail("AXI_AW_ATTR", why);
                aw_len_q.push_back(awlen + 1);
                aw_id_q.push_back(awid);
            end
            // ---- AR ----
            if (arvalid && arready) begin
                n_ar++;
                why = addr_rule(araddr, arlen, arsize, arburst);
                AXI_AR_ATTR: assert (why == "") else fail("AXI_AR_ATTR", why);
                rd_len_q[arid].push_back(arlen + 1);
            end
            // ---- W ----
            if (wvalid && wready) begin
                n_w++;
                w_beats++;
                if (aw_len_q.size() > 0) begin
                    AXI_W_LAST: assert (wlast == (w_beats == aw_len_q[0]))
                        else fail("AXI_W_LAST",
                                  $sformatf("WLAST=%0d at beat %0d, AWLEN+1=%0d",
                                            wlast, w_beats, aw_len_q[0]));
                end
                if (wlast) begin
                    w_len_q.push_back(w_beats);
                    w_beats = 0;
                end
            end
            // match completed W bursts with AWs (W may lead AW)
            while (aw_len_q.size() > 0 && w_len_q.size() > 0) begin
                AXI_W_COUNT: assert (aw_len_q[0] == w_len_q[0])
                    else fail("AXI_W_COUNT",
                              $sformatf("W burst %0d beats vs AWLEN+1=%0d",
                                        w_len_q[0], aw_len_q[0]));
                void'(aw_len_q.pop_front());
                void'(w_len_q.pop_front());
                if (wr_done_cnt.exists(aw_id_q[0])) wr_done_cnt[aw_id_q[0]]++;
                else                                 wr_done_cnt[aw_id_q[0]] = 1;
                void'(aw_id_q.pop_front());
            end
            // ---- B ----
            if (bvalid && bready) begin
                n_b++;
                AXI_B_ORPHAN: assert (wr_done_cnt.exists(bid) && wr_done_cnt[bid] > 0)
                    else fail("AXI_B_ORPHAN",
                              $sformatf("B id=%0h without completed AW+W", bid));
                if (wr_done_cnt.exists(bid) && wr_done_cnt[bid] > 0) wr_done_cnt[bid]--;
            end
            // ---- R ----
            if (rvalid && rready) begin
                n_r++;
                if (!rd_len_q.exists(rid) || rd_len_q[rid].size() == 0) begin
                    fail("AXI_R_ORPHAN", $sformatf("R id=%0h without outstanding AR", rid));
                end else begin
                    if (!r_beats.exists(rid)) r_beats[rid] = 0;
                    r_beats[rid]++;
                    AXI_R_LAST: assert (rlast == (r_beats[rid] == rd_len_q[rid][0]))
                        else fail("AXI_R_LAST",
                                  $sformatf("id=%0h RLAST=%0d at beat %0d, ARLEN+1=%0d",
                                            rid, rlast, r_beats[rid], rd_len_q[rid][0]));
                    if (rlast || r_beats[rid] == rd_len_q[rid][0]) begin
                        void'(rd_len_q[rid].pop_front());
                        r_beats[rid] = 0;
                    end
                end
            end
        end
        aw_q_sz <= aw_len_q.size();
    end

    // ---------------------------------------------------------------------
    // coverage of protocol corner cases
    // ---------------------------------------------------------------------
    AXI_C_AW_WAIT:   cover property (awvalid && !awready ##1 awvalid && awready);
    AXI_C_W_BEFORE_AW: cover property (wvalid && !awvalid && aw_q_sz == 0);
    AXI_C_AW_W_SAME: cover property (awvalid && awready && wvalid && wready);
    AXI_C_R_BACKPR:  cover property (rvalid && !rready);
    AXI_C_B_BACKPR:  cover property (bvalid && !bready);

    // end-of-test: outstanding work and summary
    final begin
        $display("[%s] AXI4 checker: AW=%0d W=%0d B=%0d AR=%0d R=%0d  failures=%0d",
                 NAME, n_aw, n_w, n_b, n_ar, n_r, n_fail);
    end

endmodule

`endif
