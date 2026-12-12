// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_apb_timer -- standalone self-checking testbench for apb_timer.
//   Expiry instants are checked cycle-exactly against a reference model.
`timescale 1ns/1ps
`default_nettype none
module tb_apb_timer;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    logic pclken = 1;

    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));
    logic halt = 0;
    wire  irq;

    apb_timer dut (
        .pclk(clk), .presetn(rst_n), .pclken(pclken),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .dbg_halt_i(halt), .irq_o(irq), .safety_req_o()
    );

    // shared APB4 protocol checker (ip/bus/axi2apb/sva/apb4_checker.sv)
    apb4_checker #(.NAME("apb_timer"), .AW(12), .MAX_WAIT(4)) u_apb_chk (
        .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(bus.paddr), .psel(bus.psel),
        .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
        .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));

    `include "apb_timer_regs_tb.svh"

    function automatic logic [11:0] A(input int ch, input int off); return 12'(ch * 32 + off); endfunction
    localparam int LOAD = 0, VALUE = 4, CTRL = 8, IS = 12;
    function automatic logic [31:0] ctrl(input bit en, input int mode, input bit ie, input int presc);
        return {16'h0, 8'(presc), 4'h0, ie, 2'(mode), en};
    endfunction

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        bus.chk_cnt++;
        if (got !== exp) begin
            bus.err_cnt++;
            $display("[%0t] FAIL %s got=0x%08h exp=0x%08h", $time, tag, got, exp);
        end
    endtask

    // count clock cycles between expiry pulses of channel ch (seen through IS)
    longint cyc = 0;
    always @(posedge clk) cyc++;
    longint exp_t[2][$];
    always @(posedge clk) for (int c = 0; c < 2; c++)
        if (dut.g_ch[0].u_ch.expire && c == 0 || dut.g_ch[1].u_ch.expire && c == 1) exp_t[c].push_back(cyc);

    task automatic periodic_check(input int ch, input int load, input int presc, input int n);
        longint p;
        exp_t[ch].delete();
        bus.apb_write(A(ch, LOAD), load);
        bus.apb_write(A(ch, CTRL), ctrl(1, 0, 0, presc));
        wait (exp_t[ch].size() >= n + 1);
        bus.apb_write(A(ch, CTRL), ctrl(0, 0, 0, presc));
        for (int i = 1; i <= n; i++) begin
            p = exp_t[ch][i] - exp_t[ch][i - 1];
            expect_eq(32'(p), (load + 1) * (presc + 1), $sformatf("ch%0d period load=%0d presc=%0d #%0d", ch, load, presc, i));
        end
        bus.apb_write(A(ch, IS), 1);
    endtask

    initial begin
        logic [31:0] d, d2;
        bus.init();
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        // register map. CH_CTRL rw patterns set EN -> counters run on value 0
        // and set IS; harmless, IS cleared afterwards.
        apb_timer_regs_check_all(32'h0);
        bus.apb_check(12'hFFC, 32'h544D_0101, 32'hFFFF_FFFF, "IPID");
        bus.apb_write(A(0, IS), 1); bus.apb_write(A(1, IS), 1);
        expect_eq(irq, 0, "irq idle");

        // LOAD write sets VALUE immediately; disabled counter holds
        bus.apb_write(A(0, LOAD), 32'h1234);
        bus.apb_check(A(0, VALUE), 32'h1234, 32'hFFFF_FFFF, "VALUE after LOAD");
        repeat (20) @(posedge clk);
        bus.apb_check(A(0, VALUE), 32'h1234, 32'hFFFF_FFFF, "disabled holds");
        // regression (pydv rtl_bug_1): partial-PSTRB LOAD write reloads the
        // counter with the byte-merged LOAD value, not raw PWDATA
        bus.apb_write(A(0, LOAD), 100);
        bus.apb_write(A(0, LOAD), 32'h0, 4'h2);
        bus.apb_check(A(0, LOAD),  100, 32'hFFFF_FFFF, "LOAD after PSTRB=2 write of 0");
        bus.apb_check(A(0, VALUE), 100, 32'hFFFF_FFFF, "VALUE == merged LOAD (PSTRB=2)");
        bus.apb_write(A(1, LOAD), 32'h1122_3344);
        bus.apb_write(A(1, LOAD), 32'hAABB_CCDD, 4'b0101);
        bus.apb_check(A(1, LOAD),  32'h11BB_33DD, 32'hFFFF_FFFF, "LOAD byte merge (PSTRB=0101)");
        bus.apb_check(A(1, VALUE), 32'h11BB_33DD, 32'hFFFF_FFFF, "VALUE == merged LOAD (PSTRB=0101)");

        // periodic: exact period (LOAD+1)*(PRESC+1)
        periodic_check(0, 9, 0, 4);
        periodic_check(0, 0, 0, 4);          // every cycle
        periodic_check(1, 3, 4, 3);
        periodic_check(1, 0, 255, 2);
        periodic_check(0, 17, 2, 3);

        // one-shot: one expiry, stops at 0, EN cleared, IRQ
        exp_t[1].delete();
        bus.apb_write(A(1, IS), 1);
        bus.apb_write(A(1, LOAD), 20);
        bus.apb_write(A(1, CTRL), ctrl(1, 1, 1, 0));
        wait (irq === 1'b1);
        repeat (100) @(posedge clk);
        expect_eq(exp_t[1].size(), 1, "one-shot expires once");
        bus.apb_check(A(1, VALUE), 0, 32'hFFFF_FFFF, "one-shot stops at 0");
        bus.apb_check(A(1, CTRL), ctrl(0, 1, 1, 0), 32'hFFFF_FFFF, "one-shot clears EN");
        bus.apb_check(A(1, IS), 1, 32'hFFFF_FFFF, "IS.EXP set");
        bus.apb_write(A(1, IS), 1);
        expect_eq(irq, 0, "irq cleared by W1C");
        bus.apb_write(A(1, CTRL), 0);

        // free-run: wraps to 0xFFFFFFFF
        bus.apb_write(A(0, LOAD), 3);
        bus.apb_write(A(0, CTRL), ctrl(1, 2, 0, 0));
        repeat (12) @(posedge clk);
        bus.apb_read(A(0, VALUE), d);
        bus.apb_write(A(0, CTRL), ctrl(0, 2, 0, 0));
        expect_eq(d[31:8], 24'hFFFFFF, "free-run wrapped to top");
        bus.apb_check(A(0, IS), 1, 1, "free-run IS on wrap");
        bus.apb_write(A(0, IS), 1);

        // IE gating per channel, both channels -> single irq
        bus.apb_write(A(0, LOAD), 5); bus.apb_write(A(1, LOAD), 7);
        bus.apb_write(A(0, CTRL), ctrl(1, 1, 0, 0));
        bus.apb_write(A(1, CTRL), ctrl(1, 1, 1, 0));
        repeat (40) @(posedge clk);
        bus.apb_check(A(0, IS), 1, 1, "ch0 IS set with IE=0");
        expect_eq(irq, 1, "irq from ch1");
        bus.apb_write(A(1, IS), 1);
        expect_eq(irq, 0, "ch0 IS does not raise irq when IE=0");
        bus.apb_write(A(0, IS), 1);

        // dbg_halt freezes counting
        bus.apb_write(A(0, LOAD), 1000);
        bus.apb_write(A(0, CTRL), ctrl(1, 0, 0, 0));
        repeat (10) @(posedge clk);
        halt = 1;
        bus.apb_read(A(0, VALUE), d);
        repeat (50) @(posedge clk);
        bus.apb_read(A(0, VALUE), d2);
        expect_eq(d2, d, "halted counter frozen");
        halt = 0;
        repeat (10) @(posedge clk);
        bus.apb_read(A(0, VALUE), d2);
        expect_eq(d2 < d, 1, "counter resumes after halt");
        bus.apb_write(A(0, CTRL), 0);

        // LOAD rewrite while running restarts from the new value
        bus.apb_write(A(1, LOAD), 50);
        bus.apb_write(A(1, CTRL), ctrl(1, 0, 0, 0));
        repeat (20) @(posedge clk);
        bus.apb_write(A(1, LOAD), 500);
        bus.apb_read(A(1, VALUE), d);
        expect_eq(d >= 497 && d <= 500, 1, "LOAD rewrite restarts count");
        bus.apb_write(A(1, CTRL), 0);

        bus.chk_cnt++; bus.err_cnt += u_apb_chk.n_fail;
        $display("APB4 checker: %0d transfers, %0d failures", u_apb_chk.n_xfer, u_apb_chk.n_fail);
        bus.report("apb_timer");
        $finish;
    end
    initial begin #5ms; $display("TB_RESULT: FAIL apb_timer timeout"); $finish; end
endmodule
`default_nettype wire
