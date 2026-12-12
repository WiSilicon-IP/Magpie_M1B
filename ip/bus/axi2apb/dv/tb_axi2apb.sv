// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// tb_axi2apb.sv -- constrained-random testbench for axi2apb
// -----------------------------------------------------------------------------
// AXI master BFM -> axi2apb -> 7 x apb_mem_slave (random wait states,
// PSLVERR window at offset >= 0xF00). Slots 7..15 and addresses outside the
// window must give DECERR without any APB access.
// Checkers: axi4_checker on the AXI port, apb4_checker on every PSEL.
// Plusargs: +NTXN=<n> (default 4000) +PCLKDIV=<n> (1 = PCLK = ACLK)
//           +SEED handled by VCS (+ntb_random_seed=<n>)
// Result line: "TEST PASSED" / "TEST FAILED".
// =============================================================================
`timescale 1ns/1ps

module tb_axi2apb;
    import axi_tb_pkg::*;
    import bus_sb_pkg::*;

    localparam int IDW  = 5;
    localparam int NSLV = 7;

    logic clk = 0, rst_n = 0;
    always #1 clk = ~clk;

    // ---------------- PCLK enable ----------------
    int pclkdiv = 1;
    int pcnt = 0;
    logic pclken;
    always @(posedge clk) pcnt <= (pcnt + 1 >= pclkdiv) ? 0 : pcnt + 1;
    assign pclken = (pcnt == 0);

    // ---------------- AXI ----------------
    logic [IDW-1:0] awid, bid, arid, rid;
    logic [31:0] awaddr, araddr, wdata, rdata;
    logic [7:0]  awlen, arlen;
    logic [2:0]  awsize, arsize, awprot, arprot;
    logic [1:0]  awburst, arburst, bresp, rresp;
    logic [3:0]  awcache, arcache, wstrb;
    logic awlock, arlock, awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    logic arvalid, arready, rlast, rvalid, rready;

    // ---------------- APB ----------------
    logic [31:0]        paddr, pwdata;
    logic [NSLV-1:0]    psel, pready, pslverr;
    logic               penable, pwrite;
    logic [3:0]         pstrb;
    logic [2:0]         pprot;
    logic [NSLV*32-1:0] prdata;

    axi_master_bfm #(.NAME("m0"), .IDW(IDW)) u_mst (.*);

    axi2apb #(.IDW(IDW), .NSLV(NSLV)) dut (
        .clk(clk), .rst_n(rst_n), .pclken(pclken),
        .s_axi_awid(awid), .s_axi_awaddr(awaddr), .s_axi_awlen(awlen), .s_axi_awsize(awsize),
        .s_axi_awburst(awburst), .s_axi_awprot(awprot), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(wlast), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_arid(arid), .s_axi_araddr(araddr), .s_axi_arlen(arlen), .s_axi_arsize(arsize),
        .s_axi_arburst(arburst), .s_axi_arprot(arprot), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rid(rid), .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rlast(rlast),
        .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
        .pstrb(pstrb), .pprot(pprot), .prdata(prdata), .pready(pready), .pslverr(pslverr));

    axi4_checker #(.NAME("chk_axi"), .IDW(IDW), .MAX_WAIT(20000)) u_chk_axi (.*);

    genvar g;
    generate for (g = 0; g < NSLV; g++) begin : g_apb
        apb_mem_slave #(.NAME($sformatf("apb%0d", g))) u_slv (
            .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(paddr), .psel(psel[g]),
            .penable(penable), .pwrite(pwrite), .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
            .prdata(prdata[g*32 +: 32]), .pready(pready[g]), .pslverr(pslverr[g]));
        apb4_checker #(.NAME($sformatf("chk_apb%0d", g)), .MAX_WAIT(16)) u_chk (
            .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(paddr), .psel(psel[g]),
            .penable(penable), .pwrite(pwrite), .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
            .prdata(prdata[g*32 +: 32]), .pready(pready[g]), .pslverr(pslverr[g]));
    end endgenerate

    // ---------------- white-box checks ----------------
    // PSEL one-hot-or-zero; no APB access for DECERR transactions
    A_PSEL_ONEHOT: assert property (@(posedge clk) disable iff (!rst_n) $onehot0(psel));
    // shared PENABLE only together with some PSEL (bus-level APB rule)
    A_PENABLE_PSEL: assert property (@(posedge clk) disable iff (!rst_n) penable |-> |psel);

    // APB transfer coverage
    covergroup cg_apb @(posedge clk iff (rst_n && pclken && penable && (|(psel & pready))));
        option.per_instance = 1;
        wr:   coverpoint pwrite;
        err:  coverpoint (|(psel & pslverr));
        slot: coverpoint psel { bins s[] = {7'b0000001, 7'b0000010, 7'b0000100, 7'b0001000,
                                            7'b0010000, 7'b0100000, 7'b1000000}; }
        strb: coverpoint pstrb { bins none = {0}; bins full = {4'hF}; bins partial = {[1:14]}; }
        prot: coverpoint pprot;
        wr_x_err: cross wr, err;
        slot_x_wr: cross slot, wr;
    endgroup
    cg_apb u_cg_apb = new();

    // wait states of the completing transfer (value before the NBA update)
    int wait_cyc = 0;
    always @(posedge clk) if (pclken && penable) begin
        if (|(psel & pready)) wait_cyc <= 0;
        else                  wait_cyc <= wait_cyc + 1;
    end
    covergroup cg_wait @(posedge clk iff (rst_n && pclken && penable && (|(psel & pready))));
        option.per_instance = 1;
        waits: coverpoint wait_cyc { bins w0 = {0}; bins w1 = {1}; bins w2 = {2}; bins w3p = {[3:$]}; }
    endgroup
    cg_wait u_cg_wait = new();

    // ---------------- stimulus ----------------
    bus_model model;
    int ntxn = 4000;

    initial begin
        region_t r;
        int issued = 0, phase = 0;
        axi_txn ph[$];

        if (!$value$plusargs("NTXN=%d", ntxn)) ntxn = 4000;
        if (!$value$plusargs("PCLKDIV=%d", pclkdiv)) pclkdiv = 1;
        $display("tb_axi2apb: NTXN=%0d PCLKDIV=%0d", ntxn, pclkdiv);

        model = new(NSLV + 2 /* bins: -1 = outside window, slots 0..7 (7 = DECERR) */, 1);
        model.id_max = (1 << IDW) - 1;
        r = new("apb", R_APB, 32'h1000_0000, 32'h0001_0000, 20, 0, , , NSLV);
        model.regions.push_back(r);
        model.holes.push_back(32'h1001_0000);   // just above the window
        model.holes.push_back(32'h0FFF_FF00);   // just below
        model.holes.push_back(32'h1000_8000);   // slot 8 (inside window, unpopulated)
        model.holes.push_back(32'h1000_F000);   // slot 15
        model.hole_weight = 2;

        u_mst.gap_pct  = 20;
        u_mst.bp_pct   = 25;
        u_mst.max_outs = 6;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        while (issued < ntxn) begin
            automatic int n = $urandom_range(12, 1);
            model.new_phase();
            ph.delete();
            for (int i = 0; i < n && issued < ntxn; i++) begin
                automatic axi_txn t = model.gen(0);
                if (t == null) continue;
                ph.push_back(t);
                u_mst.issue(t);
                issued++;
            end
            fork
                u_mst.wait_idle();
                begin repeat (200000) @(posedge clk); $fatal(1, "timeout in phase %0d", phase); end
            join_any
            disable fork;
            foreach (ph[i]) model.check(ph[i], (ph[i].t_done - ph[i].t_issue) / 2);
            u_mst.done_q.delete();
            phase++;
        end

        repeat (20) @(posedge clk);
        $display("------------------------------------------------------------");
        $display("tb_axi2apb: txns=%0d read-beats=%0d scoreboard-fail=%0d bfm-err=%0d",
                 model.n_checked, model.n_beats, model.n_fail, u_mst.n_err);
        $display("coverage: txn=%0.2f%% apb=%0.2f%% wait=%0.2f%%",
                 model.cg_txn.get_inst_coverage(), u_cg_apb.get_inst_coverage(),
                 u_cg_wait.get_inst_coverage());
        if (model.n_fail == 0 && u_mst.n_err == 0 && u_chk_axi.n_fail == 0 && apb_fails() == 0)
            $display("TEST PASSED");
        else
            $display("TEST FAILED");
        $finish;
    end

    function automatic int apb_fails();
        int s = 0;
        s += g_apb[0].u_chk.n_fail; s += g_apb[1].u_chk.n_fail; s += g_apb[2].u_chk.n_fail;
        s += g_apb[3].u_chk.n_fail; s += g_apb[4].u_chk.n_fail; s += g_apb[5].u_chk.n_fail;
        s += g_apb[6].u_chk.n_fail;
        return s;
    endfunction

endmodule
