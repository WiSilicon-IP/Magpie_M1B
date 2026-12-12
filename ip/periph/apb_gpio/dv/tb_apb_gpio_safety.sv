// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_apb_gpio_safety -- apb_gpio with SAFETY=1 (ASIL B extension).
//   T1 HSR-GPIO-01  safe state: safety_err_i switches gpio_o/gpio_oe to SAFE_VAL/SAFE_OE
//   T2 HSR-GPIO-02  read-back: pad follows -> no error; stuck pin shorter than
//                   RB_FILT -> no error; longer -> RB_ERR, irq (RBIE), safety_req (RBREQ)
//   T3 HSR-GPIO-03  one-time lock: config writes ignored, DOUT still writable,
//                   lock cannot be cleared; parity: bit flip in a protected
//                   register -> SFT_STAT.PERR + safety_req_o
`timescale 1ns/1ps
`default_nettype none
module tb_apb_gpio_safety;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));
    wire  [31:0] gpo, gpoe;
    wire         irq, sreq;
    logic        serr = 1'b0;
    logic [31:0] ext = 32'h0;         // external drive on input pins
    logic [31:0] stuck_en = 32'h0;    // fault: pin forced to stuck_val
    logic [31:0] stuck_val = 32'h0;
    // pad model: output pins read back their driven value unless a fault is injected
    wire  [31:0] pad = (stuck_en & stuck_val) | (~stuck_en & ((gpoe & gpo) | (~gpoe & ext)));

    apb_gpio #(.SAFETY(1)) dut (
        .pclk(clk), .presetn(rst_n), .pclken(1'b1),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .gpio_i(pad), .gpio_o(gpo), .gpio_oe(gpoe), .irq_o(irq),
        .safety_err_i(serr), .safety_req_o(sreq)
    );

    apb4_checker #(.NAME("apb_gpio_safety"), .AW(12), .MAX_WAIT(4)) u_apb_chk (
        .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(bus.paddr), .psel(bus.psel),
        .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
        .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));

    `include "apb_gpio_regs_tb.svh"

    localparam logic [11:0] DOUT=12'h04, OE=12'h14, IE=12'h18, ITYPE=12'h1C, IPOL=12'h20,
                            SAFE_VAL=12'h40, SAFE_OE=12'h44, RB_EN=12'h48, RB_FILT=12'h4C,
                            RB_ERR=12'h50, SFT_CTRL=12'h54, SFT_LOCK=12'h58, SFT_STAT=12'h5C;

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        bus.chk_cnt++;
        if (got !== exp) begin
            bus.err_cnt++;
            $display("[%0t] FAIL %s got=0x%08h exp=0x%08h", $time, tag, got, exp);
        end
    endtask

    logic flipv;
    initial begin
        bus.init();
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        apb_gpio_regs_check_all(32'h0);
        bus.apb_check(SFT_STAT, 32'h1, 32'hF, "SFT_STAT: SAFETY=1, no error");
        expect_eq(sreq, 0, "safety_req_o idle");

        // ---------------------------------------------------- T1 HSR-GPIO-01
        bus.apb_write(DOUT, 32'h0000_00F0);
        bus.apb_write(OE,   32'h0000_00FF);
        bus.apb_write(SAFE_VAL, 32'h0000_000F);
        bus.apb_write(SAFE_OE,  32'h0000_0F0F);
        expect_eq(gpo,  32'h0000_00F0, "HSR-GPIO-01 normal gpio_o");
        expect_eq(gpoe, 32'h0000_00FF, "HSR-GPIO-01 normal gpio_oe");
        serr = 1'b1; #1;
        expect_eq(gpo,  32'h0000_000F, "HSR-GPIO-01 safe gpio_o");
        expect_eq(gpoe, 32'h0000_0F0F, "HSR-GPIO-01 safe gpio_oe");
        bus.apb_check(SFT_STAT, 32'h3, 32'hF, "HSR-GPIO-01 SAFE_ACT");
        bus.apb_write(DOUT, 32'hFFFF_FFFF);               // SW cannot override the safe state
        expect_eq(gpo,  32'h0000_000F, "HSR-GPIO-01 DOUT write ignored on pins in safe state");
        serr = 1'b0; #1;
        expect_eq(gpo,  32'hFFFF_FFFF, "HSR-GPIO-01 back to DOUT after safety_err_i clears");
        bus.apb_write(DOUT, 32'h0);
        bus.apb_write(OE, 32'h0);

        // ---------------------------------------------------- T2 HSR-GPIO-02
        bus.apb_write(RB_FILT, 32'd20);
        bus.apb_write(OE,      32'h0000_FF00);
        bus.apb_write(RB_EN,   32'h0000_FFFF);            // also enabled on inputs: must be ignored
        bus.apb_write(SFT_CTRL, 32'h1);                   // RBIE
        ext = 32'h0000_00AA;                              // inputs differ from DOUT: not outputs
        for (int i = 0; i < 16; i++) begin                // toggling outputs, healthy pads
            bus.apb_write(DOUT, $urandom);
        end
        repeat (40) @(posedge clk);
        bus.apb_check(RB_ERR, 32'h0, 32'hFFFF_FFFF, "HSR-GPIO-02 no error on healthy pads");
        expect_eq(irq, 0, "HSR-GPIO-02 no irq");
        // glitch shorter than the filter
        bus.apb_write(DOUT, 32'h0);
        stuck_val = 32'h0000_0100; stuck_en = 32'h0000_0100;
        repeat (10) @(posedge clk);
        stuck_en = 32'h0;
        repeat (30) @(posedge clk);
        bus.apb_check(RB_ERR, 32'h0, 32'hFFFF_FFFF, "HSR-GPIO-02 short glitch filtered");
        // stuck-at-1 on pin 9 longer than the filter
        stuck_val = 32'h0000_0200; stuck_en = 32'h0000_0200;
        repeat (40) @(posedge clk);
        bus.apb_check(RB_ERR, 32'h0000_0200, 32'hFFFF_FFFF, "HSR-GPIO-02 stuck pin 9 detected");
        expect_eq(irq, 1, "HSR-GPIO-02 RBIE irq");
        expect_eq(sreq, 0, "HSR-GPIO-02 no safety_req without RBREQ");
        bus.apb_write(SFT_CTRL, 32'h3);                   // RBIE | RBREQ
        #1 expect_eq(sreq, 1, "HSR-GPIO-02 safety_req with RBREQ");
        stuck_en = 32'h0;
        repeat (5) @(posedge clk);
        bus.apb_write(RB_ERR, 32'hFFFF_FFFF);
        #1 expect_eq(irq, 0, "HSR-GPIO-02 W1C clears irq");
        expect_eq(sreq, 0, "HSR-GPIO-02 W1C clears safety_req");
        // read-back also checks the safe state value
        bus.apb_write(SAFE_VAL, 32'h0000_FF00);
        bus.apb_write(SAFE_OE,  32'h0000_FF00);
        serr = 1'b1;
        stuck_val = 32'h0; stuck_en = 32'h0000_8000;      // pin 15 cannot reach its safe value 1
        repeat (40) @(posedge clk);
        bus.apb_check(RB_ERR, 32'h0000_8000, 32'hFFFF_FFFF, "HSR-GPIO-02 safe-state value checked");
        serr = 1'b0; stuck_en = 32'h0;
        repeat (5) @(posedge clk);
        bus.apb_write(RB_ERR, 32'hFFFF_FFFF);
        bus.apb_write(SFT_CTRL, 32'h0);

        // ---------------------------------------------------- T3 HSR-GPIO-03 lock
        bus.apb_write(SFT_LOCK, 32'h1);
        bus.apb_check(SFT_STAT, 32'h5, 32'hF, "HSR-GPIO-03 LOCKED");
        bus.apb_write(OE, 32'hDEAD_BEEF);
        bus.apb_write(IE, 32'hFFFF_FFFF);
        bus.apb_write(SAFE_VAL, 32'h1234_5678);
        bus.apb_write(RB_FILT, 32'h1);
        bus.apb_write(SFT_CTRL, 32'h3);
        bus.apb_check(OE, 32'h0000_FF00, 32'hFFFF_FFFF, "HSR-GPIO-03 OE locked");
        bus.apb_check(IE, 32'h0, 32'hFFFF_FFFF, "HSR-GPIO-03 IE locked");
        bus.apb_check(SAFE_VAL, 32'h0000_FF00, 32'hFFFF_FFFF, "HSR-GPIO-03 SAFE_VAL locked");
        bus.apb_check(RB_FILT, 32'd20, 32'hFFFF, "HSR-GPIO-03 RB_FILT locked");
        bus.apb_check(SFT_CTRL, 32'h0, 32'h3, "HSR-GPIO-03 SFT_CTRL locked");
        bus.apb_write(DOUT, 32'h0000_5A00);
        bus.apb_check(DOUT, 32'h0000_5A00, 32'hFFFF_FFFF, "HSR-GPIO-03 DOUT not locked");
        bus.apb_write(SFT_LOCK, 32'h0);
        bus.apb_check(SFT_LOCK, 32'h1, 32'h1, "HSR-GPIO-03 lock cannot be cleared");
        bus.apb_check(SFT_STAT, 32'h4, 32'hC, "HSR-GPIO-03 no parity error after legal writes");
        expect_eq(sreq, 0, "HSR-GPIO-03 no safety_req yet");
        // parity: single-bit upset in the stored OE register
        flipv = ~dut.u_regs.r_oe_val[3];
        force dut.u_regs.r_oe_val[3] = flipv;
        @(posedge clk); #1 release dut.u_regs.r_oe_val[3];
        repeat (2) @(posedge clk);
        bus.apb_check(SFT_STAT, 32'hC, 32'hC, "HSR-GPIO-03 PERR on OE bit flip");
        expect_eq(sreq, 1, "HSR-GPIO-03 safety_req_o on parity error");

        bus.report("apb_gpio_safety");
        $finish;
    end

    initial begin #2ms; $display("TB_RESULT: FAIL apb_gpio_safety timeout"); $finish; end
endmodule
`default_nettype wire
