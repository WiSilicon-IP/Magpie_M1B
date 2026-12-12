// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_apb_uart -- standalone self-checking testbench for apb_uart.
//   * generated register tests (reset / decode / RW / PSTRB)
//   * TX checked by an independent serial monitor, RX driven by a serial model
//   * frame formats 5..8 bits, parity none/even/odd, 1/2 stop bits
//   * parity / frame errors, TX and RX overflow, thresholds, RX timeout,
//     flush, internal loopback, interrupt output
`timescale 1ns/1ps
`default_nettype none
module tb_apb_uart;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;          // 100 MHz PCLK
    logic pclken = 1;

    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));
    wire tx, irq;
    logic rx_drv = 1'b1;

    apb_uart dut (
        .pclk(clk), .presetn(rst_n), .pclken(pclken),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .uart_tx_o(tx), .uart_rx_i(rx_drv), .irq_o(irq)
    );

    // shared APB4 protocol checker (ip/bus/axi2apb/sva/apb4_checker.sv)
    apb4_checker #(.NAME("apb_uart"), .AW(12), .MAX_WAIT(4)) u_apb_chk (
        .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(bus.paddr), .psel(bus.psel),
        .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
        .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));

    `include "apb_uart_regs_tb.svh"

    localparam logic [11:0] TXDATA=12'h000, RXDATA=12'h004, STATUS=12'h008, CTRL=12'h00C,
                            BAUD=12'h010, FIFOCTRL=12'h014, IE=12'h018, IS=12'h01C, IPID=12'hFFC;

    // ---------------- line format shared by model and monitor ----------------
    int div = 3;              // BAUD.DIV
    int nd = 8;               // data bits
    bit paren = 0, parodd = 0, stop2 = 0;
    function automatic int bit_clks(); return (div + 1) * 16; endfunction
    function automatic logic [31:0] ctrl_word(bit txen, bit rxen, bit loop_);
        return {24'h0, loop_, stop2, parodd, paren, 2'(nd - 5), rxen, txen};
    endfunction

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        bus.chk_cnt++;
        if (got !== exp) begin
            bus.err_cnt++;
            $display("[%0t] FAIL %s got=0x%08h exp=0x%08h", $time, tag, got, exp);
        end
    endtask

    // ---------------- serial driver (into uart_rx_i) ----------------
    task automatic line_send(input logic [7:0] b, input bit bad_par = 0, input bit bad_stop = 0);
        logic p;
        p = (^(b & ((1 << nd) - 1))) ^ parodd ^ bad_par;
        rx_drv = 0; repeat (bit_clks()) @(posedge clk);
        for (int i = 0; i < nd; i++) begin rx_drv = b[i]; repeat (bit_clks()) @(posedge clk); end
        if (paren) begin rx_drv = p; repeat (bit_clks()) @(posedge clk); end
        rx_drv = ~bad_stop; repeat (bit_clks()) @(posedge clk);
        rx_drv = 1; repeat (bit_clks()) @(posedge clk);     // idle gap
    endtask

    // ---------------- serial monitor (on uart_tx_o) ----------------
    logic [7:0] mon_q[$];
    int mon_perr = 0, mon_ferr = 0;
    initial begin
        forever begin
            logic [7:0] b; logic p;
            @(negedge tx);
            repeat (bit_clks() / 2) @(posedge clk);
            if (tx !== 1'b0) continue;                // glitch
            b = 0;
            for (int i = 0; i < nd; i++) begin repeat (bit_clks()) @(posedge clk); b[i] = tx; end
            if (paren) begin
                repeat (bit_clks()) @(posedge clk); p = tx;
                if (p !== ((^b) ^ parodd)) mon_perr++;
            end
            repeat (bit_clks()) @(posedge clk); if (tx !== 1'b1) mon_ferr++;
            if (stop2) begin repeat (bit_clks()) @(posedge clk); if (tx !== 1'b1) mon_ferr++; end
            mon_q.push_back(b);
        end
    end

    task automatic wait_tx_idle();
        logic [31:0] s;
        do begin repeat (50) @(posedge clk); bus.apb_read(STATUS, s); end while (s[4]);
        repeat (bit_clks()) @(posedge clk);
    endtask

    task automatic tx_check(input logic [7:0] data[$]);
        logic [7:0] m;
        mon_q.delete();
        foreach (data[i]) bus.apb_write(TXDATA, data[i]);
        wait_tx_idle();
        expect_eq(mon_q.size(), data.size(), $sformatf("TX count nd=%0d par=%0d/%0d stop2=%0d", nd, paren, parodd, stop2));
        foreach (data[i]) if (i < mon_q.size())
            expect_eq(mon_q[i], data[i] & ((1 << nd) - 1), $sformatf("TX byte %0d", i));
        expect_eq(mon_perr + mon_ferr, 0, "TX parity/stop as seen by monitor");
    endtask

    task automatic rx_read_expect(input logic [7:0] b, input bit perr = 0, input bit ferr = 0, input string tag = "RX");
        logic [31:0] d;
        bus.apb_read(RXDATA, d);
        expect_eq(d, {22'h0, perr, ferr, b & 8'((1 << nd) - 1)}, tag);
    endtask

    // ---------------- test sequence ----------------
    initial begin
        logic [31:0] d;
        logic [7:0] q[$];
        bus.init();
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        // 1. register map
        apb_uart_regs_check_all(32'h0);
        bus.apb_check(IPID, 32'h5541_0100, 32'hFFFF_FFFF, "IPID");
        bus.apb_check(STATUS, 32'h0000_000A, 32'hFFFF_FFFF, "STATUS idle");
        expect_eq(irq, 0, "irq idle");
        expect_eq(tx, 1, "tx idle high");

        bus.apb_write(BAUD, div);

        // 2. TX/RX across frame formats
        for (int k = 0; k < 4; k++) begin
            for (int pm = 0; pm < 3; pm++) begin
                for (int s2 = 0; s2 < 2; s2++) begin
                    nd = 8 - k; paren = (pm != 0); parodd = (pm == 2); stop2 = s2;
                    bus.apb_write(CTRL, ctrl_word(1, 1, 0));
                    q = '{8'h55, 8'hA3, 8'h00, 8'hFF, 8'($urandom)};
                    tx_check(q);
                    line_send(8'h3C);
                    line_send(8'hC5);
                    rx_read_expect(8'h3C, 0, 0, $sformatf("RX nd=%0d pm=%0d s2=%0d #0", nd, pm, s2));
                    rx_read_expect(8'hC5, 0, 0, $sformatf("RX nd=%0d pm=%0d s2=%0d #1", nd, pm, s2));
                    bus.apb_check(RXDATA, 32'h8000_0000, 32'hFFFF_FFFF, "RXDATA empty");
                end
            end
        end

        // 3. parity and frame errors + interrupts
        nd = 8; paren = 1; parodd = 0; stop2 = 0;
        bus.apb_write(CTRL, ctrl_word(1, 1, 0));
        bus.apb_write(IE, 32'h30);                // PERR | FERR
        line_send(8'h12, 1, 0);
        expect_eq(irq, 1, "irq on parity error");
        bus.apb_check(IS, 32'h10, 32'h7C, "IS.PERR");
        rx_read_expect(8'h12, 1, 0, "RX with PERR flag");
        bus.apb_write(IS, 32'h10);
        expect_eq(irq, 0, "irq cleared after W1C");
        line_send(8'h34, 0, 1);
        bus.apb_check(IS, 32'h20, 32'h7C, "IS.FERR");
        rx_read_expect(8'h34, 0, 1, "RX with FERR flag");
        bus.apb_check(RXDATA, 32'h8000_0000, 32'hFFFF_FFFF, "no re-trigger after FERR");
        bus.apb_write(IS, 32'h7C);
        bus.apb_write(IE, 0);

        // 4. TX overflow (TX disabled so FIFO only fills)
        paren = 0;
        bus.apb_write(CTRL, ctrl_word(0, 1, 0));
        for (int i = 0; i < 17; i++) bus.apb_write(TXDATA, i);
        bus.apb_read(STATUS, d);
        expect_eq(d[12:8], 16, "TXLVL full");
        expect_eq(d[0], 1, "TXFULL");
        bus.apb_check(IS, 32'h40, 32'h40, "IS.TXOVR");
        bus.apb_write(IS, 32'h40);
        // flush then confirm empty
        bus.apb_write(FIFOCTRL, 32'h1_0000);
        bus.apb_check(STATUS, 32'h0000_0002, 32'h0000_1F03, "TX flushed");

        // 5. TX threshold interrupt: level <= 2 asserts
        bus.apb_write(FIFOCTRL, 32'h0000_0002);
        bus.apb_write(IE, 32'h01);
        expect_eq(irq, 1, "TXTHR irq with empty FIFO");
        for (int i = 0; i < 3; i++) bus.apb_write(TXDATA, 8'h40 + i);
        expect_eq(irq, 0, "TXTHR irq off at level 3");
        mon_q.delete();
        bus.apb_write(CTRL, ctrl_word(1, 1, 0));
        wait (irq === 1'b1);
        expect_eq(1, 1, "TXTHR irq returns while draining");
        wait_tx_idle();
        expect_eq(mon_q.size(), 3, "drained 3 chars");
        bus.apb_write(IE, 0);

        // 6. RX overflow, RX threshold
        bus.apb_write(FIFOCTRL, 32'h0000_0300);   // RXTHR=3
        bus.apb_write(IE, 32'h02);
        for (int i = 0; i < 3; i++) line_send(8'h60 + i);
        expect_eq(irq, 0, "RXTHR not yet (level 3)");
        line_send(8'h63);
        expect_eq(irq, 1, "RXTHR irq at level 4");
        for (int i = 4; i < 17; i++) line_send(8'h60 + i);
        bus.apb_read(STATUS, d);
        expect_eq(d[20:16], 16, "RXLVL full");
        bus.apb_check(IS, 32'h08, 32'h08, "IS.RXOVR");
        for (int i = 0; i < 16; i++) rx_read_expect(8'h60 + i, 0, 0, $sformatf("RX fifo order %0d", i));
        bus.apb_write(IS, 32'h7C);
        bus.apb_write(IE, 0);
        bus.apb_write(FIFOCTRL, 0);

        // 7. RX timeout: one char, wait > 32 bit times
        bus.apb_write(IE, 32'h04);
        line_send(8'h77);
        expect_eq(irq, 0, "no RXTO right after char");
        repeat (34 * bit_clks()) @(posedge clk);
        expect_eq(irq, 1, "RXTO irq");
        rx_read_expect(8'h77, 0, 0, "RX after timeout");
        bus.apb_write(IS, 32'h04);
        expect_eq(irq, 0, "RXTO cleared");
        bus.apb_write(IE, 0);

        // 8. RX flush
        line_send(8'h11); line_send(8'h22);
        bus.apb_write(FIFOCTRL, 32'h2_0000);
        bus.apb_check(RXDATA, 32'h8000_0000, 32'hFFFF_FFFF, "RX flushed");
        bus.apb_write(IS, 32'h7C);

        // 9. internal loopback: line stays idle, data comes back
        mon_q.delete();
        bus.apb_write(CTRL, ctrl_word(1, 1, 1));
        bus.apb_write(TXDATA, 8'h5A);
        bus.apb_write(TXDATA, 8'hA5);
        wait_tx_idle();
        repeat (2 * bit_clks()) @(posedge clk);
        expect_eq(mon_q.size(), 0, "no activity on tx pin in loopback");
        rx_read_expect(8'h5A, 0, 0, "loopback 0");
        rx_read_expect(8'hA5, 0, 0, "loopback 1");

        // 10. higher baud: DIV=1 and DIV=0 boundaries (DIV=0 -> tick each cycle)
        bus.apb_write(CTRL, ctrl_word(1, 1, 0));
        for (int k = 0; k < 2; k++) begin
            div = 1 - k;
            bus.apb_write(BAUD, div);
            tx_check('{8'h81, 8'h7E});
            line_send(8'h96);
            rx_read_expect(8'h96, 0, 0, $sformatf("RX div=%0d", div));
        end

        // 11. start-bit glitch rejection (low for < half a bit) and RXEN abort
        div = 3;
        bus.apb_write(BAUD, div);
        bus.apb_write(FIFOCTRL, 32'h2_0000);
        rx_drv = 0; repeat (bit_clks() / 4) @(posedge clk); rx_drv = 1;
        repeat (3 * bit_clks()) @(posedge clk);
        bus.apb_check(RXDATA, 32'h8000_0000, 32'hFFFF_FFFF, "start glitch rejected");
        bus.apb_check(STATUS, 32'h0, 32'h20, "RXBUSY clear after glitch");
        fork
            line_send(8'hE7);
            begin
                repeat (3 * bit_clks()) @(posedge clk);
                bus.apb_write(CTRL, ctrl_word(1, 0, 0));     // RXEN off mid-frame
                bus.apb_check(STATUS, 32'h0, 32'h20, "RXBUSY clear on RXEN off");
            end
        join
        bus.apb_write(CTRL, ctrl_word(1, 1, 0));            // re-enable with the line idle
        repeat (2 * bit_clks()) @(posedge clk);
        bus.apb_check(RXDATA, 32'h8000_0000, 32'hFFFF_FFFF, "aborted frame not stored");
        line_send(8'h18);
        rx_read_expect(8'h18, 0, 0, "RX works after abort");

        // pclken=0: RXDATA read is not qualified -> no pop
        line_send(8'h4D);
        pclken = 0; bus.apb_read(RXDATA, d); pclken = 1;
        rx_read_expect(8'h4D, 0, 0, "no pop while pclken=0");

        bus.chk_cnt++; bus.err_cnt += u_apb_chk.n_fail;
        $display("APB4 checker: %0d transfers, %0d failures", u_apb_chk.n_xfer, u_apb_chk.n_fail);
        bus.report("apb_uart");
        $finish;
    end

    initial begin
        #50ms;
        $display("TB_RESULT: FAIL apb_uart timeout");
        $finish;
    end
endmodule
`default_nettype wire
