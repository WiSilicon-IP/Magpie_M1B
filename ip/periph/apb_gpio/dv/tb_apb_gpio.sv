// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_apb_gpio -- standalone self-checking testbench for apb_gpio.
`timescale 1ns/1ps
`default_nettype none
module tb_apb_gpio;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    logic pclken = 1;

    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));
    logic [31:0] pin_in = 32'h0;
    wire  [31:0] gpo, gpoe;
    wire         irq;

    apb_gpio dut (
        .pclk(clk), .presetn(rst_n), .pclken(pclken),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .gpio_i(pin_in), .gpio_o(gpo), .gpio_oe(gpoe), .irq_o(irq),
        .safety_err_i(1'b0), .safety_req_o()
    );

    // shared APB4 protocol checker (ip/bus/axi2apb/sva/apb4_checker.sv)
    apb4_checker #(.NAME("apb_gpio"), .AW(12), .MAX_WAIT(4)) u_apb_chk (
        .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(bus.paddr), .psel(bus.psel),
        .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
        .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));

    `include "apb_gpio_regs_tb.svh"

    localparam logic [11:0] DIN=12'h00, DOUT=12'h04, DSET=12'h08, DCLR=12'h0C, DTGL=12'h10,
                            OE=12'h14, IE=12'h18, ITYPE=12'h1C, IPOL=12'h20, IBOTH=12'h24, IS=12'h28;

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        bus.chk_cnt++;
        if (got !== exp) begin
            bus.err_cnt++;
            $display("[%0t] FAIL %s got=0x%08h exp=0x%08h", $time, tag, got, exp);
        end
    endtask

    task automatic settle(); repeat (4) @(posedge clk); endtask

    initial begin
        logic [31:0] r, v;
        bus.init();
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        // register map (IS: inputs are 0 and IPOL resets high, so level events
        // are inactive; ITYPE=0 level -> IS stays 0)
        apb_gpio_regs_check_all(32'h0);
        bus.apb_check(12'hFFC, 32'h4750_0101, 32'hFFFF_FFFF, "IPID");
        expect_eq(gpo, 0, "gpio_o reset"); expect_eq(gpoe, 0, "gpio_oe reset"); expect_eq(irq, 0, "irq reset");

        // outputs, direction, atomic set/clear/toggle
        bus.apb_write(OE, 32'hFFFF_0000);
        expect_eq(gpoe, 32'hFFFF_0000, "gpio_oe follows OE");
        bus.apb_write(DOUT, 32'h1234_5678);
        expect_eq(gpo, 32'h1234_5678, "gpio_o follows DOUT");
        bus.apb_write(DSET, 32'h8000_0001);
        bus.apb_check(DOUT, 32'h9234_5679, 32'hFFFF_FFFF, "DOUT after SET");
        bus.apb_write(DCLR, 32'h1200_0008);
        bus.apb_check(DOUT, 32'h8034_5671, 32'hFFFF_FFFF, "DOUT after CLR");
        bus.apb_write(DTGL, 32'hFFFF_FFFF);
        bus.apb_check(DOUT, 32'h7FCB_A98E, 32'hFFFF_FFFF, "DOUT after TGL");
        bus.apb_write(DSET, 32'h0000_00FF, 4'h1);             // byte strobe honoured
        bus.apb_write(DCLR, 32'hFFFF_FFFF, 4'h8);
        bus.apb_check(DOUT, 32'h00CB_A9FF, 32'hFFFF_FFFF, "SET/CLR with PSTRB");
        bus.apb_check(DSET, 32'h0, 32'hFFFF_FFFF, "DOUT_SET reads 0");
        // random set/clr/tgl against a model
        v = 32'h00CB_A9FF;
        for (int i = 0; i < 200; i++) begin
            r = $urandom;
            case ($urandom_range(3))
            0: begin bus.apb_write(DSET, r); v |= r;  end
            1: begin bus.apb_write(DCLR, r); v &= ~r; end
            2: begin bus.apb_write(DTGL, r); v ^= r;  end
            3: begin bus.apb_write(DOUT, r); v = r;   end
            endcase
            expect_eq(gpo, v, $sformatf("random dout op %0d", i));
        end

        // input synchronizer: DIN follows pins with 2-cycle latency
        for (int i = 0; i < 50; i++) begin
            r = $urandom; pin_in = r; settle();
            bus.apb_check(DIN, r, 32'hFFFF_FFFF, "DIN");
        end
        pin_in = 0; settle();
        bus.apb_write(IS, 32'hFFFF_FFFF);

        // edge interrupts: bits 0-7 rising, 8-15 falling, 16-23 both
        bus.apb_write(ITYPE, 32'h00FF_FFFF);
        bus.apb_write(IPOL,  32'h0000_00FF);
        bus.apb_write(IBOTH, 32'h00FF_0000);
        bus.apb_write(IS, 32'hFFFF_FFFF);
        bus.apb_check(IS, 32'h0, 32'h00FF_FFFF, "IS clear before edges");
        pin_in = 32'h00FF_FFFF; settle();                       // rising everywhere
        bus.apb_check(IS, 32'h00FF_00FF, 32'h00FF_FFFF, "rising: rise + both");
        expect_eq(irq, 0, "no irq while IE=0");
        bus.apb_write(IE, 32'h0000_0001);
        expect_eq(irq, 1, "irq when IE & IS");
        bus.apb_write(IS, 32'h00FF_00FF);
        expect_eq(irq, 0, "irq clears with W1C");
        pin_in = 32'h0; settle();                                // falling everywhere
        bus.apb_check(IS, 32'h00FF_FF00, 32'h00FF_FFFF, "falling: fall + both");
        bus.apb_write(IS, 32'hFFFF_FFFF);
        bus.apb_check(IS, 32'h0, 32'h00FF_FFFF, "edge flags stay cleared");
        // a pulse shorter than... 1 cycle wide pulse on a synchronized pin still caught
        @(posedge clk); #1 pin_in[3] = 1; @(posedge clk); #1 pin_in[3] = 0; settle();
        bus.apb_check(IS, 32'h0000_0008, 32'h00FF_FFFF, "1-cycle pulse caught (rising)");
        bus.apb_write(IS, 32'hFFFF_FFFF);
        bus.apb_write(IE, 0);

        // level interrupts on bits 24-31: 24-27 high, 28-31 low
        bus.apb_write(ITYPE, 32'h0000_0000);
        bus.apb_write(IPOL,  32'h0F00_0000);
        settle();
        bus.apb_write(IS, 32'hFFFF_FFFF);                       // bits 28-31 (low) re-set at once
        bus.apb_check(IS, 32'hF000_0000, 32'hFF00_0000, "level low active at pins=0");
        pin_in = 32'hFF00_0000; settle();
        bus.apb_write(IS, 32'hFFFF_FFFF);
        bus.apb_check(IS, 32'h0F00_0000, 32'hFF00_0000, "level high active, low inactive");
        bus.apb_write(IE, 32'h0100_0000);
        expect_eq(irq, 1, "level irq asserted");
        bus.apb_write(IS, 32'h0100_0000);
        expect_eq(irq, 1, "level irq re-asserts while level holds");
        pin_in[24] = 0; settle();
        bus.apb_write(IS, 32'h0100_0000);
        expect_eq(irq, 0, "level irq gone after source removed + W1C");
        bus.apb_write(IE, 0);

        // pclken=0: transfer not qualified -> write ignored
        bus.apb_write(DOUT, 32'h1111_0000);
        pclken = 0; bus.apb_write(DOUT, 32'hDEAD_BEEF); pclken = 1;
        bus.apb_check(DOUT, 32'h1111_0000, 32'hFFFF_FFFF, "write ignored while pclken=0");

        bus.chk_cnt++; bus.err_cnt += u_apb_chk.n_fail;
        $display("APB4 checker: %0d transfers, %0d failures", u_apb_chk.n_xfer, u_apb_chk.n_fail);
        bus.report("apb_gpio");
        $finish;
    end
    initial begin #5ms; $display("TB_RESULT: FAIL apb_gpio timeout"); $finish; end
endmodule
`default_nettype wire
