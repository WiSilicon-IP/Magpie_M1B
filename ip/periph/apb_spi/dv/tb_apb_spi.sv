// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// tb_apb_spi : unit testbench for apb_spi (Magpie_M1A dv)
//
//   T1  register reset / RW tests (regtool-generated include)
//   T2  DUT master -> behavioural slave, 4 modes x 3 frame sizes x MSB/LSB
//   T3  behavioural master -> DUT slave, same matrix
//   T4  DUT master <-> DUT slave (two instances)
//   T5  loopback, manual CS, RX overflow, DONE/RXWM interrupts, flush
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`include "apb_if.sv"

module tb_apb_spi;
  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;                        // 100 MHz

  apb_if #(.AW(12)) bus  (.pclk(clk), .presetn(rst_n));   // DUT A
  apb_if #(.AW(12)) busb (.pclk(clk), .presetn(rst_n));   // DUT B

  // ---------------------------------------------------------- DUT A
  wire a_sck_o, a_sck_oe, a_mosi_o, a_mosi_oe, a_miso_o, a_miso_oe, a_cs_oe, a_irq;
  wire [3:0] a_cs_n;
  // ---------------------------------------------------------- DUT B
  wire b_sck_o, b_sck_oe, b_mosi_o, b_mosi_oe, b_miso_o, b_miso_oe, b_cs_oe, b_irq;
  wire [3:0] b_cs_n;
  // ---------------------------------------------------------- BFMs
  wire s_miso, s_miso_en;
  wire m_sck, m_cs_n, m_mosi, m_act;

  // bus selection: 0 = A master -> slave BFM, 1 = master BFM -> A slave,
  //                2 = A master -> B slave
  int sel = 0;

  wire sck_net  = (sel == 1) ? m_sck  : a_sck_oe ? a_sck_o : 1'b0;
  wire cs_net   = (sel == 1) ? m_cs_n : a_cs_n[0];
  wire mosi_net = (sel == 1) ? m_mosi : a_mosi_o;
  wire miso_net = (sel == 0) ? s_miso : (sel == 1) ? a_miso_o : b_miso_o;

  apb_spi u_a (
    .pclk(clk), .presetn(rst_n), .pclken(1'b1),
    .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
    .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
    .pready(bus.pready), .prdata(bus.prdata), .pslverr(bus.pslverr),
    .irq_o(a_irq),
    .sck_o(a_sck_o), .sck_oe(a_sck_oe), .sck_i(sck_net),
    .mosi_o(a_mosi_o), .mosi_oe(a_mosi_oe), .mosi_i(mosi_net),
    .miso_i(miso_net), .miso_o(a_miso_o), .miso_oe(a_miso_oe),
    .cs_n_o(a_cs_n), .cs_n_oe(a_cs_oe), .cs_n_i(cs_net)
  );

  apb_spi u_b (
    .pclk(clk), .presetn(rst_n), .pclken(1'b1),
    .psel(busb.psel), .penable(busb.penable), .pwrite(busb.pwrite), .paddr(busb.paddr),
    .pwdata(busb.pwdata), .pstrb(busb.pstrb), .pprot(busb.pprot),
    .pready(busb.pready), .prdata(busb.prdata), .pslverr(busb.pslverr),
    .irq_o(b_irq),
    .sck_o(b_sck_o), .sck_oe(b_sck_oe), .sck_i(sck_net),
    .mosi_o(b_mosi_o), .mosi_oe(b_mosi_oe), .mosi_i(mosi_net),
    .miso_i(1'b0), .miso_o(b_miso_o), .miso_oe(b_miso_oe),
    .cs_n_o(b_cs_n), .cs_n_oe(b_cs_oe), .cs_n_i((sel == 2) ? a_cs_n[0] : 1'b1)
  );

  spi_slave_bfm  u_sbfm (.sck(sck_net), .cs_n((sel == 0) ? a_cs_n[0] : 1'b1),
                         .mosi(mosi_net), .miso(s_miso), .miso_en(s_miso_en));
  spi_master_bfm u_mbfm (.sck(m_sck), .cs_n(m_cs_n), .mosi(m_mosi), .miso(miso_net),
                         .active(m_act));

  // ---------------------------------------------------------- register map
  // APB4 protocol checkers on both DUT ports (shared ip/bus/axi2apb/sva)
  apb4_checker #(.NAME("dut_a"), .AW(12)) u_chk_a (
    .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(bus.paddr), .psel(bus.psel),
    .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
    .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));
  apb4_checker #(.NAME("dut_b"), .AW(12)) u_chk_b (
    .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(busb.paddr), .psel(busb.psel),
    .penable(busb.penable), .pwrite(busb.pwrite), .pwdata(busb.pwdata), .pstrb(busb.pstrb),
    .pprot(busb.pprot), .prdata(busb.prdata), .pready(busb.pready), .pslverr(busb.pslverr));

  localparam CTRL = 12'h00, STATUS = 12'h04, CLKDIV = 12'h08, CS = 12'h0C,
             TXDATA = 12'h10, RXDATA = 12'h14, INT_EN = 12'h18, INT_STAT = 12'h1C,
             FIFO_CTRL = 12'h20, ID = 12'hFFC;

  function automatic logic [31:0] ctrl_word(bit en, bit mstr, bit cpol, bit cpha, bit lsbf,
                                            int fs, bit loop = 0, bit rxdis = 0);
    return {14'd0, rxdis, loop, 6'd0, fs[1:0], 3'd0, lsbf, cpha, cpol, mstr, en};
  endfunction

  function automatic int nb(int fs); return (fs == 0) ? 8 : (fs == 1) ? 16 : 32; endfunction
  function automatic logic [31:0] msk(int fs);
    return (fs == 0) ? 32'hFF : (fs == 1) ? 32'hFFFF : 32'hFFFF_FFFF;
  endfunction

  int local_err = 0;
  task automatic fail(string s);
    local_err++; bus.err_cnt++;
    $display("[%0t] FAIL: %s", $time, s);
  endtask

  task automatic wait_idle(ref int to);
    logic [31:0] st;
    to = 0;
    do begin bus.apb_read(STATUS, st); to++; end
    while ((st[0] || !st[1]) && to < 20000);
    if (to >= 20000) fail("timeout waiting master idle");
  endtask

  // ---------------------------------------------------------- T2
  task automatic t_master_to_bfm(bit cpol, bit cpha, bit lsbf, int fs);
    logic [31:0] tx[4], rd;
    int to;
    sel = 0;
    u_sbfm.cpol = cpol; u_sbfm.cpha = cpha; u_sbfm.lsbf = lsbf; u_sbfm.nbits = nb(fs);
    u_sbfm.rxq.delete(); u_sbfm.txq.delete();
    bus.apb_write(CTRL, ctrl_word(0, 1, cpol, cpha, lsbf, fs));
    bus.apb_write(FIFO_CTRL, 32'hC000_0000);              // flush both
    bus.apb_write(CTRL, ctrl_word(1, 1, cpol, cpha, lsbf, fs));
    foreach (tx[i]) begin
      tx[i] = $urandom & msk(fs);
      u_sbfm.txq.push_back($urandom & msk(fs));
    end
    begin
      logic [31:0] exp_miso[$] = u_sbfm.txq;
      foreach (tx[i]) bus.apb_write(TXDATA, tx[i]);
      wait_idle(to);
      if (u_sbfm.rxq.size() != 4) fail($sformatf("T2 m%0d%0d l%0d fs%0d: bfm got %0d frames", cpol, cpha, lsbf, fs, u_sbfm.rxq.size()));
      foreach (tx[i]) begin
        if (i < u_sbfm.rxq.size() && u_sbfm.rxq[i] !== tx[i])
          fail($sformatf("T2 mode%0d%0d lsb%0d fs%0d MOSI[%0d] got %h exp %h", cpol, cpha, lsbf, fs, i, u_sbfm.rxq[i], tx[i]));
        bus.apb_read(RXDATA, rd);
        if (rd !== exp_miso[i])
          fail($sformatf("T2 mode%0d%0d lsb%0d fs%0d MISO[%0d] got %h exp %h", cpol, cpha, lsbf, fs, i, rd, exp_miso[i]));
      end
    end
  endtask

  // ---------------------------------------------------------- T3
  task automatic t_bfm_to_slave(bit cpol, bit cpha, bit lsbf, int fs);
    logic [31:0] tx[], rx[], stx[3], rd;
    sel = 1;
    u_mbfm.cpol = cpol; u_mbfm.cpha = cpha; u_mbfm.lsbf = lsbf; u_mbfm.nbits = nb(fs);
    u_mbfm.idle();
    bus.apb_write(CTRL, ctrl_word(0, 0, cpol, cpha, lsbf, fs));
    bus.apb_write(FIFO_CTRL, 32'hC000_0000);
    bus.apb_write(CTRL, ctrl_word(1, 0, cpol, cpha, lsbf, fs));
    foreach (stx[i]) begin stx[i] = $urandom & msk(fs); bus.apb_write(TXDATA, stx[i]); end
    tx = new[3];
    foreach (tx[i]) tx[i] = $urandom & msk(fs);
    u_mbfm.xfer(tx, rx);
    repeat (10) @(posedge clk);
    foreach (tx[i]) begin
      if (rx[i] !== stx[i])
        fail($sformatf("T3 mode%0d%0d lsb%0d fs%0d MISO[%0d] got %h exp %h", cpol, cpha, lsbf, fs, i, rx[i], stx[i]));
      bus.apb_read(RXDATA, rd);
      if (rd !== tx[i])
        fail($sformatf("T3 mode%0d%0d lsb%0d fs%0d MOSI[%0d] got %h exp %h", cpol, cpha, lsbf, fs, i, rd, tx[i]));
    end
    bus.apb_check(STATUS, 32'h0000_0002, 32'h0000_FF0B, "T3 slave idle, TX empty");
  endtask

  // ---------------------------------------------------------- T4
  task automatic t_dut_to_dut(bit cpol, bit cpha, bit lsbf, int fs);
    logic [31:0] mt[5], st[5], rd;
    int to;
    sel = 2;
    bus.apb_write (CTRL, ctrl_word(0, 1, cpol, cpha, lsbf, fs));
    busb.apb_write(CTRL, ctrl_word(0, 0, cpol, cpha, lsbf, fs));
    bus.apb_write (FIFO_CTRL, 32'hC000_0000);
    busb.apb_write(FIFO_CTRL, 32'hC000_0000);
    bus.apb_write (CLKDIV, 32'd3);                        // SCK = PCLK/8 (slave limit)
    busb.apb_write(CTRL, ctrl_word(1, 0, cpol, cpha, lsbf, fs));
    foreach (st[i]) begin st[i] = $urandom & msk(fs); busb.apb_write(TXDATA, st[i]); end
    bus.apb_write (CTRL, ctrl_word(1, 1, cpol, cpha, lsbf, fs));
    foreach (mt[i]) begin mt[i] = $urandom & msk(fs); bus.apb_write(TXDATA, mt[i]); end
    wait_idle(to);
    foreach (mt[i]) begin
      busb.apb_read(RXDATA, rd);
      if (rd !== mt[i]) fail($sformatf("T4 mode%0d%0d lsb%0d fs%0d s<-m[%0d] got %h exp %h", cpol, cpha, lsbf, fs, i, rd, mt[i]));
      bus.apb_read(RXDATA, rd);
      if (rd !== st[i]) fail($sformatf("T4 mode%0d%0d lsb%0d fs%0d m<-s[%0d] got %h exp %h", cpol, cpha, lsbf, fs, i, rd, st[i]));
    end
    bus.apb_write(CLKDIV, 32'd1);
    busb.apb_write(CTRL, 32'h0);
  endtask

  // ---------------------------------------------------------- T5
  task automatic t_misc();
    logic [31:0] rd;
    int to;
    sel = 0;
    u_sbfm.cpol = 0; u_sbfm.cpha = 0; u_sbfm.lsbf = 0; u_sbfm.nbits = 8;
    u_sbfm.rxq.delete(); u_sbfm.txq.delete();
    // loopback
    bus.apb_write(CTRL, ctrl_word(1, 1, 0, 1, 0, 1, 1));
    bus.apb_write(FIFO_CTRL, 32'hC000_0000);
    bus.apb_write(INT_STAT, 32'h1F);
    bus.apb_write(TXDATA, 32'hBEEF);
    wait_idle(to);
    bus.apb_check(RXDATA, 32'hBEEF, 32'hFFFF_FFFF, "T5 loopback");
    bus.apb_check(INT_STAT, 32'h10, 32'h10, "T5 DONE set");
    // RX overflow: 10 frames into an 8-deep RX FIFO
    bus.apb_write(INT_STAT, 32'h1F);
    bus.apb_write(INT_EN, 32'h04);
    for (int i = 0; i < 8; i++) bus.apb_write(TXDATA, i);
    wait_idle(to);
    bus.apb_check(STATUS, 32'h0008_0018, 32'h000F_0018, "T5 RX full lvl 8");
    for (int i = 0; i < 2; i++) bus.apb_write(TXDATA, 32'h55);
    wait_idle(to);
    bus.apb_check(INT_STAT, 32'h04, 32'h04, "T5 RXOVF");
    if (a_irq !== 1'b1) fail("T5 irq not raised on RXOVF");
    for (int i = 0; i < 8; i++) bus.apb_check(RXDATA, i, 32'hFFFF, $sformatf("T5 rx[%0d]", i));
    bus.apb_write(INT_STAT, 32'h04);
    if (a_irq !== 1'b0) fail("T5 irq not cleared");
    // RX watermark
    bus.apb_write(INT_EN, 32'h02);
    bus.apb_write(FIFO_CTRL, 32'h0002_0000);              // RXWM = 2
    bus.apb_write(TXDATA, 1); bus.apb_write(TXDATA, 2);
    wait_idle(to);
    if (a_irq !== 1'b0) fail("T5 RXWM early");
    bus.apb_write(TXDATA, 3);
    wait_idle(to);
    if (a_irq !== 1'b1) fail("T5 RXWM not raised");
    bus.apb_write(FIFO_CTRL, 32'h8000_0000);              // RX flush
    bus.apb_check(STATUS, 32'h0, 32'h000F_0008, "T5 RX flushed");
    bus.apb_write(INT_EN, 32'h0);
    // manual CS: CS stays low across two separate bursts
    bus.apb_write(CTRL, ctrl_word(1, 1, 0, 0, 0, 0, 0, 1));
    bus.apb_write(CS, 32'h0000_0301);
    #1; if (a_cs_n[0] !== 1'b0) fail("T5 manual CS not asserted");
    bus.apb_write(TXDATA, 32'hA5);
    wait_idle(to);
    if (a_cs_n[0] !== 1'b0) fail("T5 manual CS dropped");
    bus.apb_write(CS, 32'h0000_0101);
    #1; if (a_cs_n[0] !== 1'b1) fail("T5 manual CS not released");
    bus.apb_check(STATUS, 32'h0, 32'h000F_0008, "T5 RXDIS kept FIFO empty");
    bus.apb_write(CS, 32'h1);
    bus.apb_check(RXDATA, 32'h0, 32'hFFFF_FFFF, "T5 empty RXDATA reads 0");
    bus.apb_write(CTRL, 32'h0);
  endtask

  // ---------------------------------------------------------- main
  `include "apb_spi_regs_tb.svh"

  initial begin
    bus.init(); busb.init();
    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (2) @(posedge clk);

    bus.apb_check(ID, 32'h5350_0100, 32'hFFFF_FFFF, "ID");
    apb_spi_regs_check_all(32'h0);
    // undefined address -> PSLVERR
    begin logic [31:0] d; bus.apb_read(12'h80, d); if (!bus.last_slverr) fail("no PSLVERR on hole"); end

    for (int m = 0; m < 4; m++)
      for (int fs = 0; fs < 3; fs++)
        for (int l = 0; l < 2; l++) begin
          t_master_to_bfm(m[1], m[0], l, fs);
          t_bfm_to_slave (m[1], m[0], l, fs);
          t_dut_to_dut   (m[1], m[0], l, fs);
        end
    bus.apb_write(CTRL, 32'h0);
    t_misc();

    busb.err_cnt += 0;
    bus.err_cnt += busb.err_cnt;
    bus.err_cnt += u_chk_a.n_fail + u_chk_b.n_fail;
    $display("APB4 checker: A xfer=%0d fail=%0d, B xfer=%0d fail=%0d", u_chk_a.n_xfer, u_chk_a.n_fail, u_chk_b.n_xfer, u_chk_b.n_fail);
    bus.report("apb_spi");
    $finish;
  end

  initial begin
    #50ms;
    $display("TB_RESULT: FAIL apb_spi global timeout");
    $finish;
  end
endmodule
