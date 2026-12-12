// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_master_bfm.sv -- non-blocking AXI4 master BFM (32-bit data)
// -----------------------------------------------------------------------------
// issue(t)   : queue a transaction; AW/W/AR drivers run independently, so many
//              transactions can be outstanding and W may lead AW.
// Responses are matched per ID in order; finished transactions get t.done=1
// and are pushed to 'done_q'.
// Knobs: valid gap probability, ready backpressure probability, W-lead.
// =============================================================================
`ifndef AXI_MASTER_BFM_SV
`define AXI_MASTER_BFM_SV

module axi_master_bfm
    import axi_tb_pkg::*;
#(
    parameter string  NAME = "mst",
    parameter integer IDW  = 4
) (
    input  logic            clk,
    input  logic            rst_n,
    output logic [IDW-1:0]  awid,
    output logic [31:0]     awaddr,
    output logic [7:0]      awlen,
    output logic [2:0]      awsize,
    output logic [1:0]      awburst,
    output logic            awlock,
    output logic [3:0]      awcache,
    output logic [2:0]      awprot,
    output logic            awvalid,
    input  logic            awready,
    output logic [31:0]     wdata,
    output logic [3:0]      wstrb,
    output logic            wlast,
    output logic            wvalid,
    input  logic            wready,
    input  logic [IDW-1:0]  bid,
    input  logic [1:0]      bresp,
    input  logic            bvalid,
    output logic            bready,
    output logic [IDW-1:0]  arid,
    output logic [31:0]     araddr,
    output logic [7:0]      arlen,
    output logic [2:0]      arsize,
    output logic [1:0]      arburst,
    output logic            arlock,
    output logic [3:0]      arcache,
    output logic [2:0]      arprot,
    output logic            arvalid,
    input  logic            arready,
    input  logic [IDW-1:0]  rid,
    input  logic [31:0]     rdata,
    input  logic [1:0]      rresp,
    input  logic            rlast,
    input  logic            rvalid,
    output logic            rready
);

    // knobs (percent)
    int unsigned gap_pct   = 30;   // idle cycles between VALIDs
    int unsigned bp_pct    = 30;   // READY low on B/R
    int unsigned max_outs  = 8;    // BFM-side cap on outstanding transactions

    axi_txn aw_q[$], w_q[$], ar_q[$];
    axi_txn wr_pend[logic [IDW-1:0]][$];
    axi_txn rd_pend[logic [IDW-1:0]][$];
    axi_txn done_q[$];
    int unsigned outstanding = 0;
    int unsigned n_err = 0;

    task automatic issue(axi_txn t);
        while (outstanding >= max_outs) @(posedge clk);
        outstanding++;
        t.t_issue = $time;
        if (t.is_wr) begin
            aw_q.push_back(t);
            w_q.push_back(t);
            wr_pend[t.id[IDW-1:0]].push_back(t);
        end else begin
            ar_q.push_back(t);
            rd_pend[t.id[IDW-1:0]].push_back(t);
        end
    endtask

    task automatic wait_idle();
        while (outstanding != 0) @(posedge clk);
    endtask

    // drop every queued / outstanding transaction (used around a TB reset)
    function automatic void flush();
        aw_q.delete(); w_q.delete(); ar_q.delete();
        wr_pend.delete(); rd_pend.delete(); done_q.delete();
        outstanding = 0;
    endfunction

    function automatic bit coin(int unsigned pct);
        return ($urandom_range(99) < pct);
    endfunction

    // ---------------- AW driver ----------------
    initial begin
        awvalid = 0; awid = '0; awaddr = '0; awlen = '0; awsize = '0;
        awburst = '0; awlock = 0; awcache = '0; awprot = '0;
        forever begin
            @(posedge clk);
            if (!rst_n) begin awvalid <= 0; continue; end
            if (awvalid && !awready) continue;
            awvalid <= 0;
            if (aw_q.size() > 0 && !coin(gap_pct)) begin
                automatic axi_txn t = aw_q.pop_front();
                awid <= t.id; awaddr <= t.addr; awlen <= t.len; awsize <= t.size;
                awburst <= t.burst; awprot <= t.prot; awcache <= 4'b0011;
                awvalid <= 1;
            end
        end
    end

    // ---------------- W driver (may run ahead of AW) ----------------
    initial begin
        int beat;
        axi_txn cur;
        wvalid = 0; wdata = '0; wstrb = '0; wlast = 0;
        cur = null; beat = 0;
        forever begin
            @(posedge clk);
            if (!rst_n) begin wvalid <= 0; cur = null; beat = 0; continue; end
            if (wvalid && !wready) continue;
            if (wvalid && wready) begin
                beat++;
                if (beat > cur.len) begin cur = null; beat = 0; end
            end
            wvalid <= 0;
            if (cur == null && w_q.size() > 0) cur = w_q.pop_front();
            if (cur != null && !coin(gap_pct)) begin
                wdata  <= cur.wdata[beat];
                wstrb  <= cur.wstrb[beat];
                wlast  <= (beat == cur.len);
                wvalid <= 1;
            end
        end
    end

    // ---------------- AR driver ----------------
    initial begin
        arvalid = 0; arid = '0; araddr = '0; arlen = '0; arsize = '0;
        arburst = '0; arlock = 0; arcache = '0; arprot = '0;
        forever begin
            @(posedge clk);
            if (!rst_n) begin arvalid <= 0; continue; end
            if (arvalid && !arready) continue;
            arvalid <= 0;
            if (ar_q.size() > 0 && !coin(gap_pct)) begin
                automatic axi_txn t = ar_q.pop_front();
                arid <= t.id; araddr <= t.addr; arlen <= t.len; arsize <= t.size;
                arburst <= t.burst; arprot <= t.prot; arcache <= 4'b0011;
                arvalid <= 1;
            end
        end
    end

    // ---------------- B / R collectors ----------------
    initial begin
        bready = 0; rready = 0;
        forever begin
            @(posedge clk);
            if (!rst_n) begin bready <= 0; rready <= 0; continue; end
            // B
            if (bvalid && bready) begin
                if (!wr_pend.exists(bid) || wr_pend[bid].size() == 0) begin
                    n_err++;
                    $error("[%s] unexpected B id=%0h", NAME, bid);
                end else begin
                    automatic axi_txn t = wr_pend[bid].pop_front();
                    t.bresp = bresp; t.done = 1; t.t_done = $time;
                    done_q.push_back(t);
                    outstanding--;
                end
            end
            // R
            if (rvalid && rready) begin
                if (!rd_pend.exists(rid) || rd_pend[rid].size() == 0) begin
                    n_err++;
                    $error("[%s] unexpected R id=%0h", NAME, rid);
                end else begin
                    automatic axi_txn t = rd_pend[rid][0];
                    t.rdata.push_back(rdata);
                    t.rresp.push_back(rresp);
                    if (rlast != (t.rdata.size() == t.len + 1)) begin
                        n_err++;
                        $error("[%s] RLAST mismatch %s beat %0d", NAME, t.sprint(), t.rdata.size());
                    end
                    if (t.rdata.size() == t.len + 1) begin
                        void'(rd_pend[rid].pop_front());
                        t.done = 1; t.t_done = $time;
                        done_q.push_back(t);
                        outstanding--;
                    end
                end
            end
            bready <= !coin(bp_pct);
            rready <= !coin(bp_pct);
        end
    end

endmodule

`endif
