// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_apb_wdt_safety -- apb_wdt with SAFETY=1 (ASIL B safety watchdog, R16/R19).
//   pclk 100 MHz, wdt_clk 20 MHz (independent, not a multiple of pclk phase).
//   T1  HSR-WDT-07 self-test: timeout / window / sequence only set flags
//   T2  HSR-WDT-01/02/03 correct windowed two-key feeding, sticky EN, one-time lock
//   T3  HSR-WDT-05 pre-warning before the timeout failure; outputs + cause
//   T4  HSR-WDT-01 window violation      T5 HSR-WDT-02 sequence errors
//   T6  HSR-WDT-04 / HSR-SYS-08 pclk stopped: failure, wdt_rst_o and wdt_err_o
//       driven with pclk stopped
//   T7  HSR-WDT-04 wdt_clk stopped: pclk side detects
//   T8  HSR-WDT-06 debug halt pauses only when lc_prod_i=0
//   T9  HSR-WDT-07 duplicate counter mismatch
//   T10 HSR-WDT-03 AUTO_EN=1 instance runs out of reset
`timescale 1ns/1ps
`default_nettype none
module tb_apb_wdt_safety;
    logic clk = 0, wclk = 0, rst_n = 0, por_n = 0;
    bit   pclk_run = 1, wclk_run = 1;
    always #5  if (pclk_run) clk  = ~clk;
    always #25 if (wclk_run) wclk = ~wclk;

    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));
    logic halt = 0, prod = 0;
    wire  irq, wrst, sreq;
    wire [4:0] cause;
    wire [1:0] err;

    apb_wdt #(.SAFETY(1)) dut (
        .pclk(clk), .presetn(rst_n), .pclken(1'b1),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .dbg_halt_i(halt), .lc_prod_i(prod), .wdt_clk_i(wclk), .wdt_por_n(por_n),
        .irq_o(irq), .wdt_rst_o(wrst), .safety_req_o(sreq), .wdt_cause_o(cause), .wdt_err_o(err)
    );

    // AUTO_EN instance, no software at all
    wire a_rst, a_req;
    apb_wdt #(.SAFETY(1), .AUTO_EN(1)) dut_auto (
        .pclk(clk), .presetn(rst_n), .pclken(1'b1),
        .psel(1'b0), .penable(1'b0), .pwrite(1'b0), .paddr(12'h0), .pwdata(32'h0),
        .pstrb(4'h0), .pprot(3'h0), .prdata(), .pready(), .pslverr(),
        .dbg_halt_i(1'b0), .lc_prod_i(1'b0), .wdt_clk_i(wclk), .wdt_por_n(por_n),
        .irq_o(), .wdt_rst_o(a_rst), .safety_req_o(a_req), .wdt_cause_o(), .wdt_err_o()
    );

    apb4_checker #(.NAME("apb_wdt_safety"), .AW(12), .MAX_WAIT(4)) u_apb_chk (
        .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(bus.paddr), .psel(bus.psel),
        .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
        .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));

    `include "apb_wdt_regs_tb.svh"

    localparam logic [11:0] LOAD=12'h00, VALUE=12'h04, CTRL=12'h08, FEED=12'h0C, IS=12'h10,
                            LOCK=12'h14, WINDOW=12'h18, WARN=12'h1C, CLKMON=12'h20, SFT_STAT=12'h24;
    localparam logic [31:0] K1 = 32'hA5A5_A5A5, K2 = 32'h5A5A_5A5A;
    // CTRL bits: EN 0, IE 1, RSTEN 2, TEST 4, PRESC 15:8

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        bus.chk_cnt++;
        if (got !== exp) begin
            bus.err_cnt++;
            $display("[%0t] FAIL %s got=0x%08h exp=0x%08h", $time, tag, got, exp);
        end
    endtask
    task automatic do_reset();
        pclk_run = 1; wclk_run = 1; halt = 0; prod = 0;
        rst_n = 0; por_n = 0; repeat (4) @(posedge clk); #1; por_n = 1; rst_n = 1; repeat (2) @(posedge clk);
    endtask
    task automatic feed(); bus.apb_write(FEED, K1); bus.apb_write(FEED, K2); endtask
    task automatic wait_cfg();
        logic [31:0] s;
        do bus.apb_read(SFT_STAT, s); while (s[3]);
        repeat (20) @(posedge wclk);                    // let a status round trip settle
    endtask
    function automatic logic [31:0] val(); return dut.g_safe.u_wdom.value; endfunction
    task automatic wait_val_le(input logic [31:0] lim);
        wait (dut.g_safe.u_wdom.value <= lim);
    endtask

    logic [31:0] r, v1, v2;
    logic flipv;
    initial begin
        bus.init();
        do_reset();
        apb_wdt_regs_check_all(32'h0);
        do_reset();                                      // the RW test may lock / enable
        bus.apb_check(SFT_STAT, 32'h1, 32'h3F, "SFT_STAT after reset (SAFETY, idle)");
        expect_eq(err, 2'b01, "wdt_err_o ok after reset");

        $display("[%0t] --- T1", $time);
        // ---------------------------------------------- T1 HSR-WDT-07 self-test
        bus.apb_write(LOAD, 32'd30);
        bus.apb_write(WINDOW, 32'd10);
        bus.apb_write(CTRL, 32'h0000_0013);              // TEST | IE | EN
        wait_cfg();
        repeat (40) @(posedge wclk);                     // no feed: timeout in test mode
        repeat (20) @(posedge wclk);
        bus.apb_read(IS, r);
        expect_eq(r[0], 1, "HSR-WDT-07 test: IS.TO on timeout");
        wait (dut.g_safe.u_wdom.value > 20 && dut.g_safe.u_wdom.value < 28); feed();       // VALUE > WINDOW
        repeat (20) @(posedge wclk);
        bus.apb_write(FEED, K2);                         // wrong order
        repeat (20) @(posedge wclk);
        bus.apb_read(IS, r);
        expect_eq(r[3], 1, "HSR-WDT-07 test: IS.WINERR on early feed");
        expect_eq(r[4], 1, "HSR-WDT-07 test: IS.SEQERR on bad key");
        expect_eq({sreq, wrst, cause}, 7'h0, "HSR-WDT-07 test: no failure outputs");
        expect_eq(irq, 1, "HSR-WDT-07 test: irq on flags");
        bus.apb_write(CTRL, 32'h0000_0010);              // EN may be cleared in self-test
        bus.apb_check(CTRL, 32'h0000_0010, 32'h11, "HSR-WDT-07 EN clearable in test mode");
        bus.apb_write(IS, 32'h7F);

        $display("[%0t] --- T2", $time);
        // ---------------------------------------------- T2 HSR-WDT-01/02/03
        bus.apb_write(LOAD, 32'd60);
        bus.apb_write(WINDOW, 32'd30);
        bus.apb_write(WARN, 32'd8);
        bus.apb_write(CLKMON, 32'd4000);
        bus.apb_write(CTRL, 32'h0000_0007);              // RSTEN | IE | EN, TEST off
        bus.apb_write(LOCK, 32'h0);
        wait_cfg();
        for (int i = 0; i < 5; i++) begin
            wait_val_le(25); feed();
            wait (dut.g_safe.u_wdom.value > 25 || sreq);   // reload seen
        end
        repeat (10) @(posedge wclk);
        expect_eq({sreq, cause}, 6'h0, "HSR-WDT-01/02 correct feeding: no failure");
        bus.apb_read(IS, r); expect_eq(r[6:2], 5'h0, "HSR-WDT-01/02 no error flags");
        bus.apb_write(CTRL, 32'h0);                      // locked -> ignored
        bus.apb_check(CTRL, 32'h0000_0007, 32'h17, "HSR-WDT-03 CTRL locked, EN stays 1");
        bus.apb_write(LOCK, 32'hC0DE_5AFE);              // v1.0 unlock key has no effect
        bus.apb_check(SFT_STAT, 32'h6, 32'h6, "HSR-WDT-03 one-time lock, running");
        bus.apb_write(LOAD, 32'd5);
        bus.apb_check(LOAD, 32'd60, 32'hFFFF_FFFF, "HSR-WDT-03 LOAD locked");

        $display("[%0t] --- T3", $time);
        // ---------------------------------------------- T3 HSR-WDT-05 warn then timeout
        bus.apb_write(IS, 32'h7F);
        wait (dut.is_warn);
        expect_eq(sreq, 0, "HSR-WDT-05 pre-warning comes before the failure");
        expect_eq(irq, 1, "HSR-WDT-05 pre-warning irq");
        wait (sreq);
        #1;
        expect_eq(cause, 5'b00001, "HSR-WDT-05 cause = timeout");
        expect_eq(wrst, 1, "HSR-WDT-05 wdt_rst_o (RSTEN)");
        expect_eq(err, 2'b10, "HSR-SYS-08 wdt_err_o = failed");
        bus.apb_check(SFT_STAT, 32'h20, 32'h20, "HSR-WDT-05 SFT_STAT.FAIL");
        // ---- R19 contract (HSR-SYS-08): the rstgen asserts the system reset, POR stays high
        rst_n = 0;
        repeat (4) @(posedge wclk); repeat (4) @(posedge clk); #1;
        expect_eq(wrst, 0, "R19 wdt_rst_o clears itself after the system reset is seen");
        expect_eq(sreq, 1, "R19 safety_req_o survives the system reset");
        expect_eq(err, 2'b10, "R19 wdt_err_o survives the system reset");
        expect_eq(cause, 5'b00001, "R19 cause survives the system reset");
        rst_n = 1; repeat (5) @(posedge clk);
        bus.apb_check(SFT_STAT, 32'h60, 32'h7E0, "R19 FAIL + CAUSE=timeout readable after reboot");
        repeat (40) @(posedge wclk);
        expect_eq(wrst, 0, "R19 no new reset request after reboot (not re-armed)");
        bus.apb_write(12'h28, 32'h1);                    // FAILCLR (re-arm)
        repeat (10) @(posedge wclk); repeat (4) @(posedge clk); #1;
        expect_eq({sreq, cause}, 6'h0, "R19 FAILCLR clears the failure state");
        expect_eq(err, 2'b01, "R19 FAILCLR: wdt_err_o back to ok");
        bus.apb_check(SFT_STAT, 32'h0, 32'h7E0, "R19 SFT_STAT cleared");
        do_reset();
        expect_eq({sreq, wrst, err}, 4'b0001, "reset clears the failure");

        $display("[%0t] --- T4", $time);
        // ---------------------------------------------- T4 HSR-WDT-01 window violation
        bus.apb_write(LOAD, 32'd60); bus.apb_write(WINDOW, 32'd20);
        bus.apb_write(CTRL, 32'h0000_0005);              // RSTEN | EN
        wait_cfg();
        feed();                                           // VALUE ~55 > WINDOW
        wait (sreq || dut.g_safe.u_wdom.value == 0);
        #1 expect_eq(cause, 5'b00010, "HSR-WDT-01 cause = window violation");
        do_reset();

        $display("[%0t] --- T5", $time);
        // ---------------------------------------------- T5 HSR-WDT-02 sequence errors
        bus.apb_write(LOAD, 32'd200); bus.apb_write(CTRL, 32'h0000_0005);
        wait_cfg();
        bus.apb_write(FEED, K2);                         // KEY2 first
        #1 expect_eq(cause, 5'b00100, "HSR-WDT-02 KEY2 without KEY1");
        do_reset();
        bus.apb_write(LOAD, 32'd200); bus.apb_write(CTRL, 32'h0000_0005);
        wait_cfg();
        bus.apb_write(FEED, K1); bus.apb_write(FEED, K1);
        #1 expect_eq(cause, 5'b00100, "HSR-WDT-02 KEY1 twice");
        do_reset();
        bus.apb_write(LOAD, 32'd200); bus.apb_write(CTRL, 32'h0000_0005);
        wait_cfg();
        bus.apb_write(FEED, 32'hFEED_C0DE);              // old single key
        #1 expect_eq(cause, 5'b00100, "HSR-WDT-02 v1.0 key rejected");
        do_reset();

        $display("[%0t] --- T6", $time);
        // ---------------------------------------------- T6 HSR-WDT-04 / HSR-SYS-08 pclk stop
        bus.apb_write(LOAD, 32'd100000); bus.apb_write(CTRL, 32'h0000_0005);
        wait_cfg();
        pclk_run = 0;
        repeat (100) @(posedge wclk);
        expect_eq(cause, 5'b01000, "HSR-WDT-04 pclk stop detected in wdt_clk domain");
        expect_eq(wrst, 1, "HSR-SYS-08 wdt_rst_o asserted with pclk stopped");
        expect_eq(err, 2'b10, "HSR-SYS-08 wdt_err_o driven with pclk stopped");
        pclk_run = 1;
        do_reset();

        $display("[%0t] --- T7", $time);
        // ---------------------------------------------- T7 HSR-WDT-04 wdt_clk stop
        bus.apb_write(LOAD, 32'd100000); bus.apb_write(CLKMON, 32'd200);
        bus.apb_write(CTRL, 32'h0000_0005);
        wait_cfg();
        repeat (100) @(posedge clk);
        expect_eq(sreq, 0, "HSR-WDT-04 no false clock-stop with both clocks running");
        wclk_run = 0;
        repeat (400) @(posedge clk);
        expect_eq(cause, 5'b01000, "HSR-WDT-04 wdt_clk stop detected on the pclk side");
        expect_eq(wrst, 1, "HSR-WDT-04 reset request with wdt_clk stopped");
        do_reset();

        $display("[%0t] --- T8", $time);
        // ---------------------------------------------- T8 HSR-WDT-06 debug / lifecycle
        bus.apb_write(LOAD, 32'd100000); bus.apb_write(CTRL, 32'h0000_0001);
        wait_cfg();
        halt = 1; repeat (5) @(posedge wclk); v1 = val();
        repeat (50) @(posedge wclk); v2 = val();
        expect_eq(v2, v1, "HSR-WDT-06 lc_prod_i=0: debug halt pauses");
        prod = 1; repeat (5) @(posedge wclk); v1 = val();
        repeat (50) @(posedge wclk); v2 = val();
        if (!(v2 < v1)) begin bus.err_cnt++; $display("FAIL HSR-WDT-06 PROD: counter paused (%0d -> %0d)", v1, v2); end
        bus.chk_cnt++;
        halt = 0; prod = 0;
        do_reset();

        $display("[%0t] --- T9", $time);
        // ---------------------------------------------- T9 HSR-WDT-07 duplicate counter
        bus.apb_write(LOAD, 32'd100000); bus.apb_write(CTRL, 32'h0000_0005);
        wait_cfg();
        repeat (10) @(posedge wclk);
        flipv = ~dut.g_safe.u_wdom.value_b[7];
        force dut.g_safe.u_wdom.value_b[7] = flipv;
        @(posedge wclk); #1 release dut.g_safe.u_wdom.value_b[7];
        repeat (3) @(posedge wclk);
        expect_eq(cause[4], 1, "HSR-WDT-07 duplicate counter mismatch -> failure");
        do_reset();

        $display("[%0t] --- T10", $time);
        // ---------------------------------------------- T10 HSR-WDT-03 AUTO_EN
        repeat (20) @(posedge wclk);
        expect_eq(dut_auto.g_safe.u_wdom.run, 1, "HSR-WDT-03 AUTO_EN instance counting out of reset");
        expect_eq(a_req, 0, "HSR-WDT-03 AUTO_EN instance healthy");

        bus.report("apb_wdt_safety");
        $finish;
    end

    // negative control: +NEG removes every wdt_clk-domain failure -> the checks must fail
    initial if ($test$plusargs("NEG")) force dut.g_safe.u_wdom.fail_cause = 5'b0;

    initial begin #20ms; $display("TB_RESULT: FAIL apb_wdt_safety timeout"); $finish; end
endmodule
`default_nettype wire
