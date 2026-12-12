// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_apb_timer_safety -- apb_timer with SAFETY=1 (ASIL B extension).
//   T1 HSR-TMR-02  DUAL mode: channel 1 follows channel 0 (periodic, prescaler,
//                  one-shot), no mismatch while healthy; fault in channel 1's
//                  counter -> CMPERR + safety_req_o
//   T2 HSR-TMR-01  one-time lock of CH_LOAD/CH_CTRL/SFT_CTRL; bit flip in a
//                  protected register -> PERR + safety_req_o
`timescale 1ns/1ps
`default_nettype none
module tb_apb_timer_safety;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));
    wire irq, sreq;
    logic halt = 1'b0;

    apb_timer #(.SAFETY(1)) dut (
        .pclk(clk), .presetn(rst_n), .pclken(1'b1),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .dbg_halt_i(halt), .irq_o(irq), .safety_req_o(sreq)
    );

    apb4_checker #(.NAME("apb_timer_safety"), .AW(12), .MAX_WAIT(4)) u_apb_chk (
        .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(bus.paddr), .psel(bus.psel),
        .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
        .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));

    `include "apb_timer_regs_tb.svh"

    localparam logic [11:0] LOAD0=12'h00, VAL0=12'h04, CTRL0=12'h08, IS0=12'h0C,
                            LOAD_1=12'h20, VAL1=12'h24, CTRL1=12'h28, IS1=12'h2C,
                            SFT_CTRL=12'h40, SFT_LOCK=12'h44, SFT_STAT=12'h48;

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        bus.chk_cnt++;
        if (got !== exp) begin
            bus.err_cnt++;
            $display("[%0t] FAIL %s got=0x%08h exp=0x%08h", $time, tag, got, exp);
        end
    endtask

    // count expiry events of both channels independently
    int n_exp0 = 0, n_exp1 = 0;
    always @(posedge clk) begin
        if (dut.exp_ev[0]) n_exp0++;
        if (dut.exp_ev[1]) n_exp1++;
    end

    logic [31:0] v0, v1;
    logic flipv;
    bit part1_done = 0;
    initial begin
        bus.init();
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        apb_timer_regs_check_all(32'h0);
        bus.apb_check(SFT_STAT, 32'h1, 32'h1F, "SFT_STAT: SAFETY=1, idle");
        expect_eq(sreq, 0, "safety_req_o idle");

        // ---------------------------------------------------- T1 HSR-TMR-02
        // channel 1 is deliberately programmed differently: DUAL must ignore it
        bus.apb_write(LOAD_1, 32'd7);
        bus.apb_write(CTRL1, 32'h0000_0301);              // PRESC=3, periodic, EN
        bus.apb_write(SFT_CTRL, 32'h1);                   // DUAL
        bus.apb_check(SFT_STAT, 32'h1, 32'h18, "HSR-TMR-02 not armed before CH_LOAD0");
        bus.apb_write(CTRL0, 32'h0000_0100);              // PRESC=1, periodic, disabled
        bus.apb_write(LOAD0, 32'd50);                     // arms the comparator
        bus.apb_check(SFT_STAT, 32'h8, 32'h18, "HSR-TMR-02 armed");
        bus.apb_write(CTRL0, 32'h0000_0101);              // EN
        n_exp0 = 0; n_exp1 = 0;
        repeat (600) @(posedge clk);
        @(posedge clk); v0 = dut.value[0]; v1 = dut.value[1];
        expect_eq(v1, v0, "HSR-TMR-02 channel 1 value follows channel 0");
        expect_eq(n_exp1, n_exp0, "HSR-TMR-02 same number of expiries");
        if (n_exp0 < 4) begin bus.err_cnt++; $display("FAIL HSR-TMR-02 too few expiries %0d", n_exp0); end
        // debug halt freezes both identically
        halt = 1'b1; repeat (50) @(posedge clk); halt = 1'b0;
        // one-shot through channel 0's CTRL
        bus.apb_write(CTRL0, 32'h0000_0003);              // one-shot, EN, PRESC=0
        bus.apb_write(LOAD0, 32'd20);
        repeat (60) @(posedge clk);
        @(posedge clk); v0 = dut.value[0]; v1 = dut.value[1];
        expect_eq(v0, 0, "HSR-TMR-02 one-shot ch0 stopped at 0");
        expect_eq(v1, 0, "HSR-TMR-02 one-shot ch1 stopped at 0");
        bus.apb_check(SFT_STAT, 32'h8, 32'h1C, "HSR-TMR-02 no mismatch while healthy");
        expect_eq(sreq, 0, "HSR-TMR-02 no safety_req while healthy");
        // fault: single-bit upset in channel 1's counter
        bus.apb_write(CTRL0, 32'h0000_0001);              // periodic, EN
        bus.apb_write(LOAD0, 32'd1000);
        repeat (30) @(posedge clk);
        flipv = ~dut.g_ch[1].u_ch.value[5];
        force dut.g_ch[1].u_ch.value[5] = flipv;
        @(posedge clk); #1 release dut.g_ch[1].u_ch.value[5];
        repeat (3) @(posedge clk);
        bus.apb_check(SFT_STAT, 32'h18, 32'h18, "HSR-TMR-02 CMPERR on channel 1 upset");
        expect_eq(sreq, 1, "HSR-TMR-02 safety_req_o on mismatch");
        bus.report("apb_timer_safety (part 1)");
        part1_done = 1;
    end

    // T2 runs on a fresh reset
    initial begin
        wait (part1_done);
        repeat (5) @(posedge clk);
        rst_n = 0; repeat (3) @(posedge clk); rst_n = 1; repeat (2) @(posedge clk);
        expect_eq(sreq, 0, "reset clears safety_req");
        // ---------------------------------------------------- T2 HSR-TMR-01
        bus.apb_write(LOAD0, 32'd100);
        bus.apb_write(CTRL0, 32'h0000_0201);
        bus.apb_write(SFT_LOCK, 32'h1);
        bus.apb_check(SFT_STAT, 32'h3, 32'h7, "HSR-TMR-01 LOCKED");
        bus.apb_write(LOAD0, 32'd5);
        bus.apb_write(CTRL0, 32'h0);
        bus.apb_write(CTRL1, 32'h1);
        bus.apb_write(SFT_CTRL, 32'h1);
        bus.apb_write(SFT_LOCK, 32'h0);
        bus.apb_check(LOAD0, 32'd100, 32'hFFFF_FFFF, "HSR-TMR-01 LOAD0 locked");
        bus.apb_check(CTRL0, 32'h0000_0201, 32'hFFFF, "HSR-TMR-01 CTRL0 locked (timer keeps running)");
        bus.apb_check(CTRL1, 32'h0, 32'hFFFF, "HSR-TMR-01 CTRL1 locked");
        bus.apb_check(SFT_CTRL, 32'h0, 32'h1, "HSR-TMR-01 SFT_CTRL locked");
        bus.apb_check(SFT_LOCK, 32'h1, 32'h1, "HSR-TMR-01 lock cannot be cleared");
        bus.apb_check(SFT_STAT, 32'h2, 32'h6, "HSR-TMR-01 no parity error after legal writes");
        flipv = ~dut.u_regs.r_ch_load0_val[17];
        force dut.u_regs.r_ch_load0_val[17] = flipv;
        @(posedge clk); #1 release dut.u_regs.r_ch_load0_val[17];
        repeat (2) @(posedge clk);
        bus.apb_check(SFT_STAT, 32'h6, 32'h6, "HSR-TMR-01 PERR on LOAD0 bit flip");
        expect_eq(sreq, 1, "HSR-TMR-01 safety_req_o on parity error");
        bus.report("apb_timer_safety");
        $finish;
    end

    initial begin #2ms; $display("TB_RESULT: FAIL apb_timer_safety timeout"); $finish; end
endmodule
`default_nettype wire
