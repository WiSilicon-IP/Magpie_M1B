// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// tb_apb_i2c : unit testbench for apb_i2c (Magpie_M1A dv)
//
//   T1 register reset/RW/decode (regtool include)
//   T2 DUT master -> BFM EEPROM slave: write, repeated-start read, stretching
//   T3 address NACK -> halt -> STOP recovery
//   T4 BFM master -> DUT slave: write bytes, read bytes with TX-empty stretch
//   T5 DUT A master <-> DUT B slave
//   T6 multi-master arbitration (A vs B masters)
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`include "apb_if.sv"

module tb_apb_i2c;
  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;                        // 100 MHz

  apb_if #(.AW(12)) bus  (.pclk(clk), .presetn(rst_n));
  apb_if #(.AW(12)) busb (.pclk(clk), .presetn(rst_n));

  // open-drain bus with pull-ups
  wire a_scl_oe, a_sda_oe, b_scl_oe, b_sda_oe, a_irq, b_irq;
  wire a_scl_o, a_sda_o, b_scl_o, b_sda_o;
  wire s_scl_low, s_sda_low, m_scl_low, m_sda_low;
  tri1 scl, sda;
  assign scl = (a_scl_oe | b_scl_oe | s_scl_low | m_scl_low) ? 1'b0 : 1'bz;
  assign sda = (a_sda_oe | b_sda_oe | s_sda_low | m_sda_low) ? 1'b0 : 1'bz;

  apb_i2c u_a (
    .pclk(clk), .presetn(rst_n), .pclken(1'b1),
    .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
    .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
    .pready(bus.pready), .prdata(bus.prdata), .pslverr(bus.pslverr), .irq_o(a_irq),
    .scl_o(a_scl_o), .scl_oe(a_scl_oe), .scl_i(scl),
    .sda_o(a_sda_o), .sda_oe(a_sda_oe), .sda_i(sda));

  apb_i2c u_b (
    .pclk(clk), .presetn(rst_n), .pclken(1'b1),
    .psel(busb.psel), .penable(busb.penable), .pwrite(busb.pwrite), .paddr(busb.paddr),
    .pwdata(busb.pwdata), .pstrb(busb.pstrb), .pprot(busb.pprot),
    .pready(busb.pready), .prdata(busb.prdata), .pslverr(busb.pslverr), .irq_o(b_irq),
    .scl_o(b_scl_o), .scl_oe(b_scl_oe), .scl_i(scl),
    .sda_o(b_sda_o), .sda_oe(b_sda_oe), .sda_i(sda));

  i2c_slave_bfm #(.ADDR(7'h50)) u_eep (.scl(scl), .sda(sda), .scl_low(s_scl_low), .sda_low(s_sda_low));
  i2c_master_bfm u_mst (.scl(scl), .sda(sda), .scl_low(m_scl_low), .sda_low(m_sda_low));

  // APB4 protocol checkers on both DUT ports (shared ip/bus/axi2apb/sva)
  apb4_checker #(.NAME("dut_a"), .AW(12)) u_chk_a (
    .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(bus.paddr), .psel(bus.psel),
    .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
    .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));
  apb4_checker #(.NAME("dut_b"), .AW(12)) u_chk_b (
    .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(busb.paddr), .psel(busb.psel),
    .penable(busb.penable), .pwrite(busb.pwrite), .pwdata(busb.pwdata), .pstrb(busb.pstrb),
    .pprot(busb.pprot), .prdata(busb.prdata), .pready(busb.pready), .pslverr(busb.pslverr));

  localparam CTRL = 12'h00, STATUS = 12'h04, CMD = 12'h08, RXDATA = 12'h0C, CLKDIV = 12'h10,
             SADDR = 12'h14, STXDATA = 12'h18, SRXDATA = 12'h1C, INT_EN = 12'h20,
             INT_STAT = 12'h24, FIFO_CTRL = 12'h28, SCLT = 12'h2C, ID = 12'hFFC;
  localparam C_START = 32'h100, C_STOP = 32'h200, C_READ = 32'h400, C_NACK = 32'h800,
             C_NOBYTE = 32'h1000;

  task automatic fail(string s);
    bus.err_cnt++;
    $display("[%0t] FAIL: %s", $time, s);
  endtask

  // Measure resolved bus edges in PCLK cycles during master data bits.
  int cycle = 0, last_fall = 0, last_rise = 0;
  int timing_mode = 0, low_samples = 0, high_samples = 0, stretched = 0;
  int start_cycle = 0, stop_cycle = 0, data_cycle = 0, start_checks = 0, stop_checks = 0, data_checks = 0, busfree_checks = 0;
  always @(posedge clk) cycle <= cycle + 1;
  always @(scl or sda) if (timing_mode == 1)
    $display("LEGACY_EDGE cycle=%0d scl=%b sda=%b", cycle, scl, sda);
  always @(posedge scl) begin
    if (timing_mode != 0 && u_a.u_core.mst == 4'd6) begin
      int n;
      n = cycle - last_fall;
      if (timing_mode == 2 && data_cycle != 0) begin
        $display("TIMING DATA_SETUP=%0d cycles", cycle - data_cycle);
        if (cycle - data_cycle < 10) fail("data setup below 100 ns");
      end
      if (last_fall != 0) begin
        low_samples++;
        if (timing_mode == 1 && n != 124 && n != 126) fail($sformatf("legacy LOW %0d", n));
        if (timing_mode == 2 && n < 136) fail($sformatf("programmed LOW %0d", n));
        if (timing_mode == 2 && n > 200) stretched++;
        $display("TIMING mode=%0d LOW=%0d cycles", timing_mode, n);
      end
    end
    last_rise = cycle;
  end
  always @(negedge scl) begin
    if (timing_mode != 0 && u_a.u_core.mst == 4'd8 && last_rise != 0) begin
      int n;
      n = cycle - last_rise;
      high_samples++;
      if ((timing_mode == 1 && n != 132) || (timing_mode == 2 && n < 142))
        fail($sformatf("HIGH %0d", n));
      $display("TIMING mode=%0d HIGH=%0d cycles", timing_mode, n);
    end
    if ((timing_mode == 2 || timing_mode == 3) && start_cycle != 0 && u_a.u_core.mst == 4'd4) begin
      $display("TIMING START_HOLD=%0d cycles", cycle - start_cycle);
      if (cycle - start_cycle < (timing_mode == 3 ? 400 : 60)) fail("START hold below mode minimum");
      start_checks++;
      start_cycle = 0;
    end
    last_fall = cycle;
  end
  always @(sda) begin
    if (timing_mode == 2 || timing_mode == 3) begin
      if (scl === 1'b0) data_cycle = cycle;
      else if (scl === 1'b1 && sda === 1'b0 && u_a.u_core.mst == 4'd3) begin
        $display("TIMING START_SETUP=%0d cycles", cycle - last_rise);
        if (cycle - last_rise < (timing_mode == 3 ? 470 : 60)) fail("START setup below mode minimum");
        if (stop_cycle != 0) begin
          $display("TIMING BUS_FREE=%0d cycles", cycle - stop_cycle);
          if (cycle - stop_cycle < (timing_mode == 3 ? 470 : 130)) fail("bus free below mode minimum");
          busfree_checks++;
        end
        start_cycle = cycle;
      end else if (scl === 1'b1 && sda === 1'b1 && u_a.u_core.mst == 4'd12) begin
        $display("TIMING STOP_SETUP=%0d cycles", cycle - last_rise);
        if (cycle - last_rise < (timing_mode == 3 ? 400 : 60)) fail("STOP setup below mode minimum");
        stop_cycle = cycle;
        stop_checks++;
      end
    end
  end
  always @(a_sda_oe) begin
    if (timing_mode == 2 && scl === 1'b0 && u_a.u_core.mst == 4'd5) begin
      $display("TIMING DATA_HOLD=%0d cycles", cycle - last_fall);
      if (cycle < last_fall || cycle - last_fall > 90) fail("data hold outside 0..900 ns");
      data_checks++;
    end
  end

  // wait until the master has executed every queued command
  task automatic wait_cmde(int max_us = 2000);
    logic [31:0] st;
    int n = 0;
    do begin #1us; bus.apb_read(INT_STAT, st); n++; end
    while (!(st[0] || st[2] || st[3]) && n < max_us);
    if (n >= max_us) fail("timeout waiting master idle");
  endtask

  task automatic wait_cmde_b(int max_us = 2000);
    logic [31:0] st;
    int n = 0;
    do begin #1us; busb.apb_read(INT_STAT, st); n++; end
    while (!(st[0] || st[2] || st[3]) && n < max_us);
    if (n >= max_us) fail("timeout waiting master B idle");
  endtask

  `include "apb_i2c_regs_tb.svh"

  logic [31:0] rd, st;
  bit ack;
  logic [7:0] b8;

  initial begin
    bus.init(); busb.init();
    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (2) @(posedge clk);

    // ------------------------------------------------ T1
    bus.apb_check(ID, 32'h4932_0100, 32'hFFFF_FFFF, "ID");
    apb_i2c_regs_check_all(32'h0);
    bus.apb_write(CTRL, 0); bus.apb_write(INT_EN, 0); bus.apb_write(INT_STAT, 32'h1FF);
    bus.apb_write(FIFO_CTRL, 32'hF);

    // ------------------------------------------------ T2 (400 kHz: DIV=61)
    bus.apb_write(CLKDIV, 61);
    bus.apb_write(CTRL, 32'h1);
    timing_mode = 1;
    bus.apb_write(CMD, C_START | (8'h50 << 1));           // addr + W
    bus.apb_write(CMD, 32'h10);                           // ptr
    bus.apb_write(CMD, 32'h11);
    bus.apb_write(CMD, 32'h22);
    bus.apb_write(CMD, 32'h33);
    bus.apb_write(CMD, C_STOP | 32'h44);
    wait_cmde();
    bus.apb_check(INT_STAT, 32'h10, 32'h1C, "T2 write DONE, no NACK/ARB");
    if (u_eep.mem[8'h10] !== 8'h11 || u_eep.mem[8'h11] !== 8'h22 ||
        u_eep.mem[8'h12] !== 8'h33 || u_eep.mem[8'h13] !== 8'h44)
      fail($sformatf("T2 EEPROM content %h %h %h %h", u_eep.mem[8'h10], u_eep.mem[8'h11],
                     u_eep.mem[8'h12], u_eep.mem[8'h13]));
    if (low_samples < 8 || high_samples < 8) fail("legacy timing samples missing");
    timing_mode = 0;
    bus.apb_write(CTRL, 0);
    bus.apb_write(SCLT, 32'h000a000c); // +12 low, +10 high PCLKs
    bus.apb_write(CTRL, 1);
    low_samples = 0; high_samples = 0; stretched = 0; timing_mode = 2;
    // read back with repeated start, slave stretching each ACK by 3 us
    u_eep.stretch = 3us;
    bus.apb_write(INT_STAT, 32'h1FF);
    bus.apb_write(CMD, C_START | (8'h50 << 1));
    bus.apb_write(CMD, 32'h10);
    bus.apb_write(CMD, C_START | (8'h50 << 1) | 1);       // repeated START, addr + R
    bus.apb_write(CMD, C_READ);
    bus.apb_write(CMD, C_READ);
    bus.apb_write(CMD, C_READ);
    bus.apb_write(CMD, C_READ | C_NACK | C_STOP);
    // Queue the next START now to measure the shortest STOP-to-START interval.
    bus.apb_write(CMD, C_START | C_STOP | C_NOBYTE);
    wait_cmde();
    timing_mode = 0;
    if (low_samples < 8 || high_samples < 8 || stretched == 0 || start_checks < 3 || stop_checks < 2 || data_checks < 1 || busfree_checks < 1) fail("programmed/stretch or setup/hold timing samples missing");
    bus.apb_write(CTRL, 0); bus.apb_write(SCLT, 0); bus.apb_write(CTRL, 1);
    u_eep.stretch = 0ns;
    bus.apb_check(STATUS, 32'h0004_0010, 32'h000F_0013, "T2 4 bytes, bus free");
    bus.apb_check(RXDATA, 32'h11, 32'hFF, "T2 rd0");
    bus.apb_check(RXDATA, 32'h22, 32'hFF, "T2 rd1");
    bus.apb_check(RXDATA, 32'h33, 32'hFF, "T2 rd2");
    bus.apb_check(RXDATA, 32'h44, 32'hFF, "T2 rd3");

    // Standard-mode repeated START, STOP and bus-free minima at 100 MHz.
    bus.apb_write(CTRL, 0);
    bus.apb_write(CLKDIV, 249);
    bus.apb_write(SCLT, 32'h00010000);
    bus.apb_write(CTRL, 1);
    bus.apb_write(INT_STAT, 32'h1FF);
    stop_cycle = 0; timing_mode = 3;
    bus.apb_write(CMD, C_START | C_NOBYTE);
    bus.apb_write(CMD, C_START | C_NOBYTE);
    bus.apb_write(CMD, C_STOP | C_NOBYTE);
    bus.apb_write(CMD, C_START | C_STOP | C_NOBYTE);
    wait_cmde();
    timing_mode = 0;
    if (start_checks < 6 || stop_checks < 4 || busfree_checks < 2)
      fail("Standard-mode setup/hold samples missing");
    bus.apb_write(CTRL, 0);
    bus.apb_write(CLKDIV, 61);
    bus.apb_write(SCLT, 0);
    bus.apb_write(CTRL, 1);

    // ------------------------------------------------ T3 NACK
    bus.apb_write(INT_STAT, 32'h1FF);
    bus.apb_write(INT_EN, 32'h4);
    bus.apb_write(CMD, C_START | (8'h23 << 1));           // nobody at 0x23
    bus.apb_write(CMD, 32'h00);                           // must not execute (halted)
    wait_cmde();
    bus.apb_check(INT_STAT, 32'h04, 32'h04, "T3 NACK flagged");
    if (a_irq !== 1'b1) fail("T3 irq on NACK");
    bus.apb_check(STATUS, 32'h0000_1002, 32'h0000_F002, "T3 halted, 1 cmd left, bus busy");
    bus.apb_write(FIFO_CTRL, 32'h1);                      // flush command FIFO
    bus.apb_write(INT_STAT, 32'h04);
    bus.apb_write(CMD, C_NOBYTE | C_STOP);
    wait_cmde();
    bus.apb_check(STATUS, 32'h0, 32'h3, "T3 bus released after STOP");
    bus.apb_write(INT_EN, 0);

    // ------------------------------------------------ T4 BFM master -> DUT slave
    bus.apb_write(SADDR, 32'h3A);
    bus.apb_write(CTRL, 32'h3);
    bus.apb_write(INT_STAT, 32'h1FF);
    u_mst.thalf = 1000ns;
    u_mst.start();
    u_mst.wr({7'h3A, 1'b0}, ack); if (!ack) fail("T4 slave did not ACK address");
    u_mst.wr(8'hC1, ack);         if (!ack) fail("T4 data0 not ACKed");
    u_mst.wr(8'hC2, ack);         if (!ack) fail("T4 data1 not ACKed");
    u_mst.wr(8'hC3, ack);         if (!ack) fail("T4 data2 not ACKed");
    u_mst.stop();
    #2us;
    bus.apb_check(INT_STAT, 32'h160, 32'h160, "T4 SADDR+SSTOP+SRXNE");
    bus.apb_check(SRXDATA, 32'hC1, 32'hFF, "T4 srx0");
    bus.apb_check(SRXDATA, 32'hC2, 32'hFF, "T4 srx1");
    bus.apb_check(SRXDATA, 32'hC3, 32'hFF, "T4 srx2");
    // master read: only 1 byte queued -> slave must stretch for the 2nd
    bus.apb_write(INT_STAT, 32'h1FF);
    bus.apb_write(STXDATA, 32'h5A);
    fork
      begin
        u_mst.start();
        u_mst.wr({7'h3A, 1'b1}, ack); if (!ack) fail("T4 read addr NACK");
        u_mst.rd(1'b1, b8); if (b8 !== 8'h5A) fail($sformatf("T4 rd0 %h", b8));
        u_mst.rd(1'b1, b8); if (b8 !== 8'hA7) fail($sformatf("T4 rd1 %h", b8));
        u_mst.rd(1'b0, b8); if (b8 !== 8'h3C) fail($sformatf("T4 rd2 %h", b8));
        u_mst.stop();
      end
      begin
        // wait for the stretch request, then supply the remaining data
        do begin #500ns; bus.apb_read(INT_STAT, st); end while (!st[7]);
        if (scl !== 1'b0) fail("T4 SCL not stretched while STXREQ");
        #5us;
        bus.apb_write(STXDATA, 32'hA7);
        bus.apb_write(STXDATA, 32'h3C);
      end
    join
    #2us;
    bus.apb_check(STATUS, 32'h0000_0040, 32'h0000_0062, "T4 slave idle, STX empty");
    // T4b: master writes 10 bytes, slave RX FIFO (8 deep) fills -> SCL stretch
    bus.apb_write(FIFO_CTRL, 32'h8);
    bus.apb_write(INT_STAT, 32'h1FF);
    fork
      begin
        u_mst.start();
        u_mst.wr({7'h3A, 1'b0}, ack); if (!ack) fail("T4b addr NACK");
        for (int i = 0; i < 10; i++) begin
          u_mst.wr(8'h80 | i, ack); if (!ack) fail($sformatf("T4b data%0d NACK", i));
        end
        u_mst.stop();
      end
      begin
        do begin #2us; bus.apb_read(STATUS, st); end while (st[27:24] != 4'd8);
        #30us;
        if (scl !== 1'b0) fail("T4b SCL not stretched with slave RX FIFO full");
        for (int i = 0; i < 10; i++) begin
          do bus.apb_read(STATUS, st); while (!st[8]);
          bus.apb_check(SRXDATA, 32'h80 | i, 32'hFF, $sformatf("T4b srx%0d", i));
        end
      end
    join
    // T4c: master read with slave TX FIFO empty at address time: the first
    // byte (MSB = 1) is supplied while SCL is stretched after the address ACK
    bus.apb_write(FIFO_CTRL, 32'h4);
    fork
      begin
        u_mst.start();
        u_mst.wr({7'h3A, 1'b1}, ack); if (!ack) fail("T4c addr NACK");
        u_mst.rd(1'b0, b8); if (b8 !== 8'hC5) fail($sformatf("T4c rd0 %h exp c5", b8));
        u_mst.stop();
      end
      begin
        do begin #500ns; bus.apb_read(INT_STAT, st); end while (!st[7]);
        #3us;
        bus.apb_write(STXDATA, 32'hC5);
      end
    join
    if (u_mst.n_viol != 0) fail($sformatf("T4 slave changed SDA while SCL high %0d times", u_mst.n_viol));
    bus.apb_write(CTRL, 32'h1);

    // ------------------------------------------------ T5 DUT A master <-> DUT B slave
    busb.apb_write(SADDR, 32'h21);
    busb.apb_write(CTRL, 32'h3);
    busb.apb_write(STXDATA, 32'h9E);
    busb.apb_write(STXDATA, 32'h9F);
    bus.apb_write(INT_STAT, 32'h1FF);
    bus.apb_write(CLKDIV, 24);                            // ~1 MHz
    bus.apb_write(CMD, C_START | (8'h21 << 1));
    bus.apb_write(CMD, 32'h71);
    bus.apb_write(CMD, 32'h72);
    bus.apb_write(CMD, C_START | (8'h21 << 1) | 1);
    bus.apb_write(CMD, C_READ);
    bus.apb_write(CMD, C_READ | C_NACK | C_STOP);
    wait_cmde();
    bus.apb_check(INT_STAT, 32'h10, 32'h1C, "T5 done");
    bus.apb_check(RXDATA, 32'h9E, 32'hFF, "T5 A rd0");
    bus.apb_check(RXDATA, 32'h9F, 32'hFF, "T5 A rd1");
    busb.apb_check(SRXDATA, 32'h71, 32'hFF, "T5 B srx0");
    busb.apb_check(SRXDATA, 32'h72, 32'hFF, "T5 B srx1");
    busb.apb_write(CTRL, 32'h0);

    // ------------------------------------------------ T6 arbitration
    bus.apb_write(INT_STAT, 32'h1FF);
    busb.apb_write(INT_STAT, 32'h1FF);
    busb.apb_write(CLKDIV, 24);
    busb.apb_write(CTRL, 32'h0);
    bus.apb_write(CTRL, 32'h0);
    bus.apb_write(SCLT, 32'h000a000c);
    busb.apb_write(SCLT, 32'h000a000c);
    bus.apb_write (CMD, C_START | (8'h50 << 1));          // A -> 0x50 (wins)
    bus.apb_write (CMD, 32'h40);
    bus.apb_write (CMD, C_STOP | 32'hE1);
    busb.apb_write(CMD, C_START | (8'h51 << 1));          // B -> 0x51 (loses at addr bit 0)
    busb.apb_write(CMD, C_STOP | 32'hE2);
    fork
      bus.apb_write (CTRL, 32'h1);
      busb.apb_write(CTRL, 32'h1);
    join
    wait_cmde();
    wait_cmde_b();
    bus.apb_check (INT_STAT, 32'h10, 32'h1C, "T6 A won");
    busb.apb_check(INT_STAT, 32'h08, 32'h08, "T6 B ARBLOST");
    if (u_eep.mem[8'h40] !== 8'hE1) fail($sformatf("T6 EEPROM got %h", u_eep.mem[8'h40]));

    bus.err_cnt += busb.err_cnt;
    bus.chk_cnt += busb.chk_cnt;
    bus.err_cnt += u_chk_a.n_fail + u_chk_b.n_fail;
    $display("APB4 checker: A xfer=%0d fail=%0d, B xfer=%0d fail=%0d", u_chk_a.n_xfer, u_chk_a.n_fail, u_chk_b.n_xfer, u_chk_b.n_fail);
    bus.report("apb_i2c");
    $finish;
  end

  initial begin
    #100ms;
    $display("TB_RESULT: FAIL apb_i2c global timeout");
    $finish;
  end
endmodule
