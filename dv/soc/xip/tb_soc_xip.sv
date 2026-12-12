// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// ---------------------------------------------------------------------------
// tb_soc_xip.sv -- SoC v2.0 XIP execution: magpie_m1b_soc_top #(FLASH_XIP=1,
// RESET_PC=0x3000_0000) with the Macronix MX66U2G45G vendor model on the QSPI
// pins (model not in the repository). The program image (+IMG=<hex of 32-bit
// words>, linked at 0x3000_0000) is loaded into the flash array before reset
// is released; the CPU fetches every instruction from the flash (no I-cache
// yet). Console characters = CPU stores to 0x1000_0000; end marker = store to
// 0x2001_FFF0 (C0DED00E = main returned, BAD00000 = trap).
// ---------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_soc_xip #(parameter CRC = 0);   // CRC=1: boot from ROM stub, CRC-protected image (HSR-XIP-03)
    reg clk = 0, por_n = 0;
    always #1 clk = ~clk;                         // 500 MHz

    wire [31:0] gpio_o, gpio_oe, pc, instr; wire [2:0] cause; wire [3:0] cs;
    wire tx, tdo, trap, sck, sck_oe, mosi, mosi_oe, miso_o, miso_oe, cs_oe, scl_o, scl_oe, sda_o, sda_oe, can_tx;
    wire       q_sck, q_cs_n;
    wire [3:0] q_o, q_oe;
    tri1 [3:0] q_io;
    genvar gi;
    for (gi = 0; gi < 4; gi++) begin : g_io
        assign q_io[gi] = q_oe[gi] ? q_o[gi] : 1'bz;
    end

    magpie_m1b_soc_top #(.RESET_PC(CRC ? 32'h0000_0000 : 32'h3000_0000), .ROM_HEX(CRC ? "rom_crc.hex" : ""),
                     .FLASH_XIP(1), .FLASH_LINE_CRC(CRC)) dut (
        .clk(clk), .por_n(por_n), .tck(1'b0), .tms(1'b1), .tdi(1'b0), .tdo(tdo), .uart_tx_o(tx), .uart_rx_i(1'b1),
        .gpio_i(32'h0), .gpio_o(gpio_o), .gpio_oe(gpio_oe), .spi_sck_o(sck), .spi_sck_oe(sck_oe), .spi_sck_i(1'b0),
        .spi_mosi_o(mosi), .spi_mosi_oe(mosi_oe), .spi_mosi_i(1'b0), .spi_miso_o(miso_o), .spi_miso_oe(miso_oe), .spi_miso_i(1'b1),
        .spi_cs_n_o(cs), .spi_cs_n_oe(cs_oe), .spi_cs_n_i(1'b1), .i2c_scl_o(scl_o), .i2c_scl_oe(scl_oe), .i2c_scl_i(1'b1),
        .i2c_sda_o(sda_o), .i2c_sda_oe(sda_oe), .i2c_sda_i(1'b1), .can_tx_o(can_tx), .can_rx_i(1'b1),
        .qspi_sck_o(q_sck), .qspi_cs_n_o(q_cs_n), .qspi_io_o(q_o), .qspi_io_oe(q_oe), .qspi_io_i(q_io),
        .trap(trap), .rst_cause(cause), .dbg_pc(pc), .dbg_instr(instr));

    MX66U2G45GXRI54 flash (.SCLK(q_sck), .CS(q_cs_n), .SI(q_io[0]), .SO(q_io[1]), .SIO2(q_io[2]), .SIO3(q_io[3]), .RESET(1'b1));

    // program image -> flash array (back door), before reset release
    localparam int MAXW = 1 << 18;                // 1 MB
    logic [31:0] img [0:MAXW-1];
    string fn;
    int bad_line;
    int nw = 0;
    initial begin
        if (!$value$plusargs("IMG=%s", fn)) fn = "flash.hex";
        for (int i = 0; i < MAXW; i++) img[i] = 32'hxxxx_xxxx;
        $readmemh(fn, img);
        #100;
        for (int i = 0; i < MAXW && img[i] !== 32'hxxxx_xxxx; i++) begin
            for (int b = 0; b < 4; b++) flash.mxArray[i*4 + b] = img[i][8*b +: 8];
            nw++;
        end
        $display("TB: %0d words loaded into the flash model from %s", nw, fn);
        // error injection (CRC=1 only): flip one bit of the stored CRC of window line +BADLINE
        // (record = 36 B at 36*L, CRC in bytes 32..35); +VICTIM = address of that line
        if ($value$plusargs("BADLINE=%d", bad_line)) begin
            flash.mxArray[36*bad_line + 32] ^= 8'h01;
            $display("TB: ERRINJ corrupted stored CRC of window line %0d", bad_line);
        end
        #(1_600_000);                             // tVSL (vendor example_tb)
        por_n = 1;
    end

    reg [31:0] vic_addr = 32'hffff_ffff;
    longint vic_ar = 0, n_icsafe = 0, n_xipierr = 0;
    initial void'($value$plusargs("VICTIM=%h", vic_addr));
    // refill bursts to the victim line (I-cache -> xbar m0) and the two safety pulses
    always @(posedge clk) begin
        if (por_n && dut.i_arvalid && dut.i_arready && dut.i_araddr[31:5] == vic_addr[31:5]) begin
            vic_ar <= vic_ar + 1; $display("TB: refill AR to victim line %h at %0t", dut.i_araddr, $time);
        end
        if (por_n && dut.ic_safety) begin n_icsafe  <= n_icsafe + 1;  $display("TB: ic_safety pulse at %0t", $time); end
        if (por_n && dut.xip_ierr)  begin n_xipierr <= n_xipierr + 1; $display("TB: xip_ierr pulse at %0t", $time); end
    end

    longint cyc = 0, fetch_wait = 0, fetches = 0;
    always @(posedge clk) begin
        if (por_n) cyc <= cyc + 1;
        if (por_n && dut.ibus_req && !dut.ibus_ready) fetch_wait <= fetch_wait + 1;
        if (por_n && dut.ibus_req && dut.ibus_ready)  fetches <= fetches + 1;
        if (dut.dbus_req && dut.dbus_ready && dut.dbus_we) begin
            if (dut.dbus_addr == 32'h1000_0000) $write("%c", dut.dbus_wdata[7:0]);
            if (dut.dbus_addr == 32'h2001_fff0) begin
                $display("\nSOC_XIP %s cycles=%0d fetches=%0d fetch_wait=%0d", (dut.dbus_wdata == 32'hc0de_d00e) ? "DONE" : "TRAP",
                         cyc, fetches, fetch_wait);
                $display("SOC_XIP_ERRCNT victim_refills=%0d ic_safety=%0d xip_ierr=%0d", vic_ar, n_icsafe, n_xipierr);
                $finish;
            end
        end
        if (cyc > 400_000_000) begin $display("\nSOC_XIP TIMEOUT pc=%h", pc); $finish; end
    end
endmodule
