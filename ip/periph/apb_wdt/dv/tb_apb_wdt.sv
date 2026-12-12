// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_apb_wdt -- standalone self-checking testbench for apb_wdt.
`timescale 1ns/1ps
`default_nettype none
module tb_apb_wdt;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    logic pclken = 1;

    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));
    logic halt = 0;
    wire  irq, wrst;

    apb_wdt #(.RST_CYCLES(16)) dut (
        .pclk(clk), .presetn(rst_n), .pclken(pclken),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .dbg_halt_i(halt), .irq_o(irq), .wdt_rst_o(wrst),
        .lc_prod_i(1'b0), .wdt_clk_i(clk), .wdt_por_n(rst_n), .safety_req_o(), .wdt_cause_o(), .wdt_err_o()
    );

    // shared APB4 protocol checker (ip/bus/axi2apb/sva/apb4_checker.sv)
    apb4_checker #(.NAME("apb_wdt"), .AW(12), .MAX_WAIT(4)) u_apb_chk (
        .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(bus.paddr), .psel(bus.psel),
        .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
        .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));

    `include "apb_wdt_regs_tb.svh"

    localparam logic [11:0] LOAD=12'h00, VALUE=12'h04, CTRL=12'h08, FEED=12'h0C, IS=12'h10, LOCK=12'h14;
    localparam logic [31:0] FEED_KEY = 32'hFEED_C0DE, UNLOCK = 32'hC0DE_5AFE;
    function automatic logic [31:0] ctrl(input bit en, input bit ie, input bit rsten, input int presc);
        return {16'h0, 8'(presc), 5'h0, rsten, ie, en};
    endfunction

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        bus.chk_cnt++;
        if (got !== exp) begin
            bus.err_cnt++;
            $display("[%0t] FAIL %s got=0x%08h exp=0x%08h", $time, tag, got, exp);
        end
    endtask

    // event timestamps
    longint cyc = 0, t_to = -1, t_rst = -1, rst_w = 0, t_en = -1;
    logic en_prev = 0;
    always @(posedge clk) begin
        cyc++;
        if (dut.en && !en_prev) t_en = cyc - 1;   // en seen 1 one edge after the write edge
        en_prev = dut.en;
        if (dut.to_set) t_to = cyc;
        if (wrst) begin if (rst_w == 0) t_rst = cyc; rst_w++; end
    end

    initial begin
        logic [31:0] d, d2;
        longint t0;
        bus.init();
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        apb_wdt_regs_check_all(32'h0);
        bus.apb_check(12'hFFC, 32'h5744_0101, 32'hFFFF_FFFF, "IPID");
        bus.apb_check(CTRL, 32'h0, 32'hFFFF_FFFF, "CTRL reset");
        bus.apb_check(LOCK, 32'h0, 32'hFFFF_FFFF, "unlocked after reset");
        bus.apb_check(VALUE, 32'hFFFF_FFFF, 32'hFFFF_FFFF, "VALUE reset");
        expect_eq({irq, wrst}, 0, "outputs idle");

        // 1. first timeout exactly (LOAD+1)*(PRESC+1) after enable, irq, reload
        bus.apb_write(LOAD, 99);
        bus.apb_write(CTRL, ctrl(1, 1, 0, 1));
        @(posedge clk); #1;
        t0 = t_en;                                  // edge at which the CTRL.EN write took effect
        wait (irq === 1'b1);
        expect_eq(32'(t_to - t0), 100 * 2, "first timeout period");
        bus.apb_read(VALUE, d);
        expect_eq(d > 90 && d <= 99, 1, "reloaded after first timeout");
        bus.apb_check(IS, 1, 1, "IS.TO");
        // without RSTEN the 2nd timeout does nothing
        repeat (250) @(posedge clk);
        expect_eq(rst_w, 0, "no reset when RSTEN=0");
        bus.apb_write(IS, 1);
        expect_eq(irq, 0, "irq cleared");

        // 2. regular feeding prevents timeout
        bus.apb_write(CTRL, ctrl(1, 1, 1, 1));
        bus.apb_write(FEED, FEED_KEY);
        for (int i = 0; i < 20; i++) begin
            repeat (150) @(posedge clk);            // < 200-cycle timeout
            bus.apb_write(FEED, FEED_KEY);
        end
        expect_eq(irq, 0, "fed: no timeout");
        bus.apb_check(IS, 0, 32'h3, "fed: IS clean");

        // 3. bad key: ignored and flagged, does not reload
        bus.apb_write(FEED, FEED_KEY);
        repeat (50) @(posedge clk);
        bus.apb_read(VALUE, d);
        bus.apb_write(FEED, 32'h1234_5678);
        bus.apb_write(FEED, FEED_KEY, 4'h7);       // partial strobes = bad key
        bus.apb_read(VALUE, d2);
        expect_eq(d2 < d, 1, "bad key does not reload");
        bus.apb_check(IS, 2, 32'h3, "IS.BADFEED");
        expect_eq(irq, 0, "BADFEED alone raises no irq");
        bus.apb_write(IS, 2);

        // 4. ISR clears TO in time -> no reset
        rst_w = 0;
        wait (irq === 1'b1);
        repeat (20) @(posedge clk);
        bus.apb_write(IS, 1);
        bus.apb_write(FEED, FEED_KEY);
        repeat (150) @(posedge clk);
        bus.apb_write(FEED, FEED_KEY);
        expect_eq(rst_w, 0, "TO cleared in time: no reset");

        // 5. TO not cleared -> reset pulse one period after first timeout
        rst_w = 0; t_rst = -1;
        wait (irq === 1'b1);
        t0 = t_to;
        wait (rst_w == 16);
        repeat (5) @(posedge clk);
        expect_eq(32'(t_rst - t0), 200 + 1, "reset one period after first timeout");
        expect_eq(32'(rst_w), 16, "reset pulse width = RST_CYCLES");
        expect_eq(wrst, 0, "reset pulse ends");
        bus.apb_write(IS, 3);
        bus.apb_write(CTRL, 0);

        // 6. lock protects LOAD and CTRL, FEED still works, unlock key
        bus.apb_write(LOAD, 500);
        bus.apb_write(CTRL, ctrl(1, 0, 0, 0));
        bus.apb_write(LOCK, 32'h0);
        bus.apb_check(LOCK, 1, 32'hFFFF_FFFF, "locked");
        bus.apb_write(CTRL, 0);
        bus.apb_write(LOAD, 7);
        bus.apb_check(CTRL, ctrl(1, 0, 0, 0), 32'hFFFF_FFFF, "CTRL write ignored when locked");
        bus.apb_check(LOAD, 500, 32'hFFFF_FFFF, "LOAD write ignored when locked");
        bus.apb_write(FEED, FEED_KEY);
        bus.apb_read(VALUE, d);
        expect_eq(d >= 497 && d <= 500, 1, "FEED works when locked");
        bus.apb_write(LOCK, UNLOCK, 4'h3);          // partial strobe: stays locked
        bus.apb_check(LOCK, 1, 32'hFFFF_FFFF, "partial unlock rejected");
        bus.apb_write(LOCK, UNLOCK ^ 32'h1);
        bus.apb_check(LOCK, 1, 32'hFFFF_FFFF, "wrong unlock rejected");
        bus.apb_write(LOCK, UNLOCK);
        bus.apb_check(LOCK, 0, 32'hFFFF_FFFF, "unlocked by key");
        bus.apb_write(CTRL, 0);
        bus.apb_check(CTRL, 0, 32'hFFFF_FFFF, "CTRL writable after unlock");

        // 7. dbg_halt pauses
        bus.apb_write(LOAD, 1000);
        bus.apb_write(CTRL, ctrl(1, 0, 0, 0));
        repeat (10) @(posedge clk);
        halt = 1;
        bus.apb_read(VALUE, d);
        repeat (100) @(posedge clk);
        bus.apb_read(VALUE, d2);
        expect_eq(d2, d, "halted");
        halt = 0;
        repeat (10) @(posedge clk);
        bus.apb_read(VALUE, d2);
        expect_eq(d2 < d, 1, "resumes");
        bus.apb_write(CTRL, 0);

        // 8. disable then re-enable reloads LOAD
        bus.apb_write(LOAD, 300);
        bus.apb_write(CTRL, ctrl(1, 0, 0, 0));
        bus.apb_check(VALUE, 300, 32'hFFFF_FF00, "EN rise loads LOAD");
        bus.apb_write(CTRL, 0);
        bus.apb_write(LOAD, 32'h1234);
        bus.apb_check(VALUE, 32'h1234, 32'hFFFF_FFFF, "VALUE follows LOAD while disabled");
        bus.apb_write(CTRL, 0);

        bus.chk_cnt++; bus.err_cnt += u_apb_chk.n_fail;
        $display("APB4 checker: %0d transfers, %0d failures", u_apb_chk.n_xfer, u_apb_chk.n_fail);
        bus.report("apb_wdt");
        $finish;
    end
    initial begin #5ms; $display("TB_RESULT: FAIL apb_wdt timeout"); $finish; end
endmodule
`default_nettype wire
