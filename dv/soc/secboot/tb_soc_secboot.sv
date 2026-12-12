// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// tb_soc_secboot.sv -- secure boot on the SoC: magpie_m1b_soc_top #(SECURE=1,
// FLASH_XIP=1, RESET_PC=0 (ROM), PMP_ENTRIES=4) runs the secure-boot ROM, which
// verifies the flash image in the Macronix vendor model.        HSR: HSR-XIP-05
// plusargs: +IMG=<flash hex> +LC=<hex> +ROT=<64 hex> +MINVER=<n>
// prints  SECBOOT APP stat=<BOOT_STAT> checks=<bits> jump_cycle=<n>   (image ran)
//         SECBOOT SAFE stat=<BOOT_STAT>                                (ROM refused)
`timescale 1ns/1ps
module tb_soc_secboot;
    reg clk = 0, por_n = 0;
    always #1 clk = ~clk;

    wire [31:0] gpio_o, gpio_oe, pc, instr; wire [2:0] cause; wire [3:0] cs;
    wire tx, tdo, trap, sck, sck_oe, mosi, mosi_oe, miso_o, miso_oe, cs_oe, scl_o, scl_oe, sda_o, sda_oe, can_tx;
    wire       q_sck, q_cs_n;
    wire [3:0] q_o, q_oe;
    tri1 [3:0] q_io;
    genvar gi;
    for (gi = 0; gi < 4; gi++) begin : g_io
        assign q_io[gi] = q_oe[gi] ? q_o[gi] : 1'bz;
    end
    reg [7:0]   lc = 8'h5A;
    reg [255:0] rot = 0;
    reg [31:0]  minver = 0;

    magpie_m1b_soc_top #(.RESET_PC(32'h0), .ROM_HEX("secboot.hex"), .FLASH_XIP(1), .SECURE(1),
                     .PMP_ENTRIES(4), .PMP_GRANULARITY(0), .MEM_FASTPATH(1)) dut (
        .clk(clk), .por_n(por_n), .tck(1'b0), .tms(1'b1), .tdi(1'b0), .tdo(tdo), .uart_tx_o(tx), .uart_rx_i(1'b1),
        .gpio_i(32'h0), .gpio_o(gpio_o), .gpio_oe(gpio_oe), .spi_sck_o(sck), .spi_sck_oe(sck_oe), .spi_sck_i(1'b0),
        .spi_mosi_o(mosi), .spi_mosi_oe(mosi_oe), .spi_mosi_i(1'b0), .spi_miso_o(miso_o), .spi_miso_oe(miso_oe), .spi_miso_i(1'b1),
        .spi_cs_n_o(cs), .spi_cs_n_oe(cs_oe), .spi_cs_n_i(1'b1), .i2c_scl_o(scl_o), .i2c_scl_oe(scl_oe), .i2c_scl_i(1'b1),
        .i2c_sda_o(sda_o), .i2c_sda_oe(sda_oe), .i2c_sda_i(1'b1), .can_tx_o(can_tx), .can_rx_i(1'b1),
        .qspi_sck_o(q_sck), .qspi_cs_n_o(q_cs_n), .qspi_io_o(q_o), .qspi_io_oe(q_oe), .qspi_io_i(q_io),
        .lc_state_i(lc), .otp_valid_i(por_n), .otp_rot_key_hash_i(rot),
        .otp_dbg_unlock_hash_i(256'h0), .otp_min_version_i(minver),
        .trap(trap), .rst_cause(cause), .dbg_pc(pc), .dbg_instr(instr));

    MX66U2G45GXRI54 flash (.SCLK(q_sck), .CS(q_cs_n), .SI(q_io[0]), .SO(q_io[1]), .SIO2(q_io[2]), .SIO3(q_io[3]), .RESET(1'b1));

    localparam int MAXW = 1 << 16;
    logic [31:0] img [0:MAXW-1];
    string fn;
    int nw = 0;
    initial begin
        if (!$value$plusargs("IMG=%s", fn)) fn = "flash.hex";
        void'($value$plusargs("LC=%h", lc));
        void'($value$plusargs("ROT=%h", rot));
        void'($value$plusargs("MINVER=%d", minver));
        for (int i = 0; i < MAXW; i++) img[i] = 32'hxxxx_xxxx;
        $readmemh(fn, img);
        #100;
        for (int i = 0; i < MAXW && img[i] !== 32'hxxxx_xxxx; i++) begin
            for (int b = 0; b < 4; b++) flash.mxArray[i*4 + b] = img[i][8*b +: 8];
            nw++;
        end
        $display("TB: %0d words in flash, lc=%02h minver=%0d", nw, lc, minver);
        #(1_600_000);
        por_n = 1;
    end

    longint cyc = 0, jump_cyc = 0, wfi_cyc = 0;
    always @(posedge clk) if (`ifdef SB_TRACE 1 `else 0 `endif && jump_cyc != 0 && dut.u_cpu.u_core.u_rf.we &&
                              (dut.u_cpu.u_core.u_rf.rd_idx == 13 || dut.u_cpu.u_core.u_rf.rd_idx == 15 || dut.u_cpu.u_core.u_rf.rd_idx == 2))
        $display("RFW t=%0d x%0d <= %h pc=%h", cyc, dut.u_cpu.u_core.u_rf.rd_idx, dut.u_cpu.u_core.u_rf.rd_data, pc);
    wire [31:0] bstat = dut.g_sec.u_sec.boot_stat;
    always @(posedge clk) begin
        if (por_n) cyc <= cyc + 1;
        if (bstat[7:0] == 8'd7 && jump_cyc == 0) jump_cyc <= cyc;
        if (dut.dbus_req && dut.dbus_gnt && dut.dbus_we) begin   // accepted request (= ready on a legacy bus)
            if (dut.dbus_addr[31:4] == 28'h2001_ffe) $display("TB mem[%h] = %h", dut.dbus_addr, dut.dbus_wdata);
            if (dut.dbus_addr == 32'h1000_0000) $write("%c", dut.dbus_wdata[7:0]);
            if (dut.dbus_addr == 32'h2001_fff0) begin
                $display("\nSECBOOT APP stat=%08h checks=%0h result=%08h jump_cycle=%0d", bstat,
                         dut.dbus_wdata == 32'hC0DE_D00E ? 15 : dut.dbus_wdata[3:0], dut.dbus_wdata, jump_cyc);
                $display("PMP cfg0=%02h cfg1=%02h addr0=%08h addr1=%08h", dut.u_cpu.u_core.u_csr.pmpcfg_r[0],
                         dut.u_cpu.u_core.u_csr.pmpcfg_r[1], dut.u_cpu.u_core.u_csr.pmpaddr_r[0], dut.u_cpu.u_core.u_csr.pmpaddr_r[1]);
                $finish;
            end
        end
        wfi_cyc <= dut.core_wfi ? wfi_cyc + 1 : 0;
        if (wfi_cyc == 2000 && bstat[15:8] != 0) begin
            $display("\nSECBOOT SAFE stat=%08h cycle=%0d", bstat, cyc);
            $finish;
        end
        if (cyc > 400_000_000) begin $display("\nSECBOOT TIMEOUT pc=%h stat=%08h", pc, bstat); $finish; end
    end
endmodule
