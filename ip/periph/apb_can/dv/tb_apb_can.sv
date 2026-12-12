// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// tb_apb_can : unit testbench for apb_can (Magpie_M1A dv)
//
//   Bus: DUT A, DUT B and a behavioural node on a wired-AND line, plus an
//   independent bus monitor that decodes and CRC-checks every frame.
//   1 Mbit/s: BRP=4 (50 ns tq), TSEG1=15 tq, TSEG2=4 tq, SJW=3 tq.
//
//   T1 register reset/RW/decode
//   T2 A->B random std/ext/RTR frames, DLC 0..8 (+ monitor cross-check)
//   T3 B->A frames
//   T4 BFM node -> A/B (bit time +1.5 % off to exercise resync)
//   T5 arbitration A vs B (simultaneous request, lower ID wins, loser retries)
//   T6 acceptance filters
//   T7 ACK error alone on the bus -> TEC to error-passive, then ACK by B
//   T8 internal loopback
//   T9 bit error injection -> error frame + retransmission, TEC/REC
//   T10 repeated errors -> bus-off -> 128x11 recovery
//   T11 abort and one-shot
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`include "apb_if.sv"

module tb_apb_can;
  import can_pkg::*;

  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;                        // 100 MHz

  apb_if #(.AW(12)) bus  (.pclk(clk), .presetn(rst_n));
  apb_if #(.AW(12)) busb (.pclk(clk), .presetn(rst_n));

  wire a_tx, b_tx, n_tx, a_irq, b_irq, canbus;
  logic inj = 1'b1;                            // error injector (0 = force dominant)
  can_bus_wand #(.N(4)) u_wand (.tx({a_tx, b_tx, n_tx, inj}), .bus(canbus));

  apb_can u_a (
    .pclk(clk), .presetn(rst_n), .pclken(1'b1),
    .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
    .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
    .pready(bus.pready), .prdata(bus.prdata), .pslverr(bus.pslverr), .irq_o(a_irq),
    .can_tx_o(a_tx), .can_rx_i(canbus));

  apb_can u_b (
    .pclk(clk), .presetn(rst_n), .pclken(1'b1),
    .psel(busb.psel), .penable(busb.penable), .pwrite(busb.pwrite), .paddr(busb.paddr),
    .pwdata(busb.pwdata), .pstrb(busb.pstrb), .pprot(busb.pprot),
    .pready(busb.pready), .prdata(busb.prdata), .pslverr(busb.pslverr), .irq_o(b_irq),
    .can_tx_o(b_tx), .can_rx_i(canbus));

  can_bfm_node u_node (.bus(canbus), .tx(n_tx));
  can_monitor  u_mon  (.bus(canbus));

  // APB4 protocol checkers on both DUT ports (shared ip/bus/axi2apb/sva)
  apb4_checker #(.NAME("dut_a"), .AW(12)) u_chk_a (
    .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(bus.paddr), .psel(bus.psel),
    .penable(bus.penable), .pwrite(bus.pwrite), .pwdata(bus.pwdata), .pstrb(bus.pstrb),
    .pprot(bus.pprot), .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr));
  apb4_checker #(.NAME("dut_b"), .AW(12)) u_chk_b (
    .clk(clk), .rst_n(rst_n), .pclken(1'b1), .paddr(busb.paddr), .psel(busb.psel),
    .penable(busb.penable), .pwrite(busb.pwrite), .pwdata(busb.pwdata), .pstrb(busb.pstrb),
    .pprot(busb.pprot), .prdata(busb.prdata), .pready(busb.pready), .pslverr(busb.pslverr));

  localparam CTRL = 12'h00, STATUS = 12'h04, BTR = 12'h08, ERRCNT = 12'h0C, CMD = 12'h10,
             INT_EN = 12'h14, INT_STAT = 12'h18, AFC = 12'h1C, AF_ID0 = 12'h20,
             AF_MSK0 = 12'h24, AF_ID1 = 12'h28, AF_MSK1 = 12'h2C, TX_ID = 12'h40,
             TX_CTRL = 12'h44, TX_D0 = 12'h48, TX_D1 = 12'h4C, RX_ID = 12'h50,
             RX_CTRL = 12'h54, RX_D0 = 12'h58, RX_D1 = 12'h5C, ID = 12'hFFC;
  localparam BTR_1M = 32'h023E_0004;           // SJW=2 TSEG2=3 TSEG1=14 BRP=4 -> 20 tq

  int n_frames = 0;

  task automatic fail(string s);
    bus.err_cnt++;
    $display("[%0t] FAIL: %s", $time, s);
  endtask

  function automatic can_frame_t rnd_frame();
    can_frame_t f;
    f.ide = $urandom_range(0, 1);
    f.rtr = ($urandom_range(0, 5) == 0);
    f.id  = f.ide ? $urandom : {$urandom_range(0, 11'h7FF), 18'd0};
    f.id[28:22] = (f.id[28:22] == 7'h7F) ? 7'h3F : f.id[28:22];   // avoid 7 recessive (CAN rule)
    f.dlc = $urandom_range(0, 9);
    foreach (f.data[i]) f.data[i] = $urandom;
    return f;
  endfunction

  // ---------------------------------------------------------- per-DUT helpers
  // (a "which" argument selects the APB interface: 0 = A, 1 = B)
  task automatic wr(int which, logic [11:0] a, logic [31:0] d);
    if (which == 0) bus.apb_write(a, d); else busb.apb_write(a, d);
  endtask
  task automatic rd(int which, logic [11:0] a, output logic [31:0] d);
    if (which == 0) bus.apb_read(a, d); else busb.apb_read(a, d);
  endtask

  task automatic load_tx(int which, can_frame_t f);
    logic [31:0] d0, d1;
    d0 = {f.data[3], f.data[2], f.data[1], f.data[0]};
    d1 = {f.data[7], f.data[6], f.data[5], f.data[4]};
    wr(which, TX_ID, f.id);
    wr(which, TX_CTRL, {26'd0, f.ide, f.rtr, f.dlc});
    wr(which, TX_D0, d0);
    wr(which, TX_D1, d1);
  endtask

  task automatic get_rx(int which, output can_frame_t f, output bit ok);
    logic [31:0] st, id, ct, d0, d1;
    rd(which, STATUS, st);
    ok = st[7];
    if (!ok) return;
    rd(which, RX_ID, id); rd(which, RX_CTRL, ct); rd(which, RX_D0, d0); rd(which, RX_D1, d1);
    wr(which, CMD, 32'h4);                     // release
    f.id = id[28:0]; f.ide = ct[5]; f.rtr = ct[4]; f.dlc = ct[3:0];
    {f.data[3], f.data[2], f.data[1], f.data[0]} = d0;
    {f.data[7], f.data[6], f.data[5], f.data[4]} = d1;
    // bytes beyond DLC are don't-care for comparison: clear
    for (int i = (f.rtr ? 0 : (f.dlc > 8 ? 8 : f.dlc)); i < 8; i++) f.data[i] = 0;
  endtask

  task automatic wait_txdone(int which, int max_us = 3000);
    logic [31:0] st;
    int n = 0;
    do begin #2us; rd(which, STATUS, st); n += 2; end while (st[0] && n < max_us);
    if (n >= max_us) fail($sformatf("node %0d TX timeout", which));
  endtask

  task automatic online(int which, logic [31:0] ctrl_extra = 0);
    wr(which, CTRL, 32'h1);
    wr(which, BTR, BTR_1M);
    wr(which, CTRL, ctrl_extra);
  endtask

  // send f from node src and check it at node dst + bus monitor
  task automatic xfer_check(int src, int dst, can_frame_t f, string tag);
    can_frame_t g;
    bit ok;
    int mon0 = u_mon.frames.size();
    load_tx(src, f);
    wr(src, CMD, 32'h1);
    wait_txdone(src);
    #20us;
    get_rx(dst, g, ok);
    for (int i = (f.rtr ? 0 : (f.dlc > 8 ? 8 : f.dlc)); i < 8; i++) f.data[i] = 0;
    if (!ok) fail({tag, ": nothing received ", fstr(f)});
    else if (!same(f, g)) fail({tag, ": got ", fstr(g), " exp ", fstr(f)});
    if (u_mon.frames.size() != mon0 + 1) fail({tag, ": monitor did not see one frame"});
    else if (!same(u_mon.frames[$], f)) fail({tag, ": monitor saw ", fstr(u_mon.frames[$])});
    n_frames++;
  endtask

  task automatic inject_crcdel(can_frame_t f, realtime tbit);
    bit s[$];
    int ai;
    frame_bits(f, s, ai);
    // B starts transmitting at the SOF sample point (80 % of bit 0)
    @(posedge u_b.tx_active);
    #(tbit * (ai - 1) - tbit * 0.7);            // CRC delimiter bit (+0.1 bit)
    inj = 0; #(tbit * 0.8); inj = 1;
  endtask

  `include "apb_can_regs_tb.svh"
  // ---- bit-exact check: bus bits at B's sample points vs. the BFM frame builder
  bit dbg_bits[$];
  bit dbg_on = 0;
  always @(posedge clk) if (dbg_on && u_b.sample_pt) dbg_bits.push_back(u_b.sampled);
  task automatic dbg_cmp(can_frame_t f);
    bit s[$]; int ai, i0, nerr;
    string a, b;
    a = ""; b = ""; nerr = 0;
    frame_bits(f, s, ai);
    i0 = 0;
    while (i0 < dbg_bits.size() && dbg_bits[i0] == 1) i0++;
    foreach (s[j]) begin
      bit exp_b = (j == ai) ? 1'b0 : s[j];             // receiver B drives the ACK
      if (i0 + j >= dbg_bits.size() || dbg_bits[i0 + j] != exp_b) nerr++;
    end
    if (nerr != 0) begin
      foreach (s[j]) a = {a, s[j] ? "1" : "0"};
      foreach (dbg_bits[j]) b = {b, dbg_bits[j] ? "1" : "0"};
      fail($sformatf("bit-exact stream mismatch (%0d bits)\nEXP %s\nGOT %s", nerr, a, b));
    end else bus.chk_cnt++;
  endtask

  can_frame_t f, g;
  bit ok, acked;
  logic [31:0] st, ec;

  initial begin
    bus.init(); busb.init();
    u_node.tbit = 1000ns; u_mon.tbit = 1000ns;
    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (2) @(posedge clk);

    // ------------------------------------------------ T1
    bus.apb_check(ID, 32'h4341_0100, 32'hFFFF_FFFF, "ID");
    apb_can_regs_check_all(32'h0);
    bus.apb_write(CTRL, 32'h1);
    bus.apb_write(INT_STAT, 32'hFF); busb.apb_write(INT_STAT, 32'hFF);
    online(0); online(1);
    #20us;                                       // bus integration
    bus.apb_check(STATUS, 32'h8, 32'h7F, "T1 A idle, error active");

    // ------------------------------------------------ T2 / T3
    for (int i = 0; i < 8; i++) begin   // bit-exact stream vs. BFM builder
      f = rnd_frame(); while (canbus !== 1) #1us; #30us;
      dbg_bits.delete(); dbg_on = 1; xfer_check(0, 1, f, "T2bit"); dbg_on = 0; dbg_cmp(f);
    end
    for (int i = 0; i < 24; i++) xfer_check(0, 1, rnd_frame(), $sformatf("T2[%0d]", i));
    for (int i = 0; i < 12; i++) xfer_check(1, 0, rnd_frame(), $sformatf("T3[%0d]", i));
    bus.apb_check (ERRCNT, 32'h0, 32'hFFFFFFFF, "T2 A no errors");
    busb.apb_check(ERRCNT, 32'h0, 32'hFFFFFFFF, "T3 B no errors");
    if (u_mon.n_bad != 0 || u_mon.n_noack != 0) fail("T2/T3 monitor saw bad/unacked frames");

    // ------------------------------------------------ T4 BFM node -> DUTs
    for (int k = 0; k < 2; k++) begin
      u_node.tbit = k ? 985ns : 1015ns;          // +/-1.5 % bit rate error
      for (int i = 0; i < 6; i++) begin
        f = rnd_frame();
        u_node.send(f, acked);
        if (!acked) fail({"T4 BFM frame not ACKed ", fstr(f)});
        #10us;
        for (int j = (f.rtr ? 0 : (f.dlc > 8 ? 8 : f.dlc)); j < 8; j++) f.data[j] = 0;
        get_rx(0, g, ok); if (!ok || !same(f, g)) fail({"T4 A rx ", fstr(f)});
        get_rx(1, g, ok); if (!ok || !same(f, g)) fail({"T4 B rx ", fstr(f)});
        n_frames++;
      end
    end
    u_node.tbit = 1000ns;

    // ------------------------------------------------ T5 arbitration
    begin
      can_frame_t fa, fb;
      fa = rnd_frame(); fa.ide = 0; fa.rtr = 0; fa.id = {11'h123, 18'd0};
      fb = rnd_frame(); fb.ide = 0; fb.rtr = 0; fb.id = {11'h122, 18'd0};   // lower: wins
      load_tx(0, fa); load_tx(1, fb);
      bus.apb_write(INT_STAT, 32'hFF); busb.apb_write(INT_STAT, 32'hFF);
      fork
        bus.apb_write (CMD, 32'h1);
        busb.apb_write(CMD, 32'h1);
      join
      wait_txdone(0); wait_txdone(1);
      #20us;
      bus.apb_check (INT_STAT, 32'h0A, 32'h0E, "T5 A lost then TXOK");
      busb.apb_check(INT_STAT, 32'h02, 32'h0E, "T5 B TXOK, no ARBLOST");
      for (int j = fa.dlc; j < 8; j++) fa.data[j] = 0;
      for (int j = fb.dlc; j < 8; j++) fb.data[j] = 0;
      get_rx(0, g, ok); if (!ok || !same(fb, g)) fail("T5 A did not receive B's frame");
      get_rx(1, g, ok); if (!ok || !same(fa, g)) fail("T5 B did not receive A's retried frame");
      if (u_mon.frames.size() < 2 || !same(u_mon.frames[$-1], fb) || !same(u_mon.frames[$], fa))
        fail("T5 bus order not B then A");
    end

    // ------------------------------------------------ T6 acceptance filters on B
    busb.apb_write(AF_ID0,  {2'b00, 11'h100, 18'd0});      // std 0x100..0x10F
    busb.apb_write(AF_MSK0, {2'b01, 11'h7F0, 18'd0});
    busb.apb_write(AF_ID1,  {2'b01, 29'h0ABC_DE00});        // ext 0x0ABCDExx
    busb.apb_write(AF_MSK1, {2'b01, 29'h1FFF_FF00});
    busb.apb_write(AFC, 32'h3);
    begin
      logic [28:0] ids[6] = '{ {11'h105,18'd0}, {11'h115,18'd0}, 29'h0ABC_DE42, 29'h0ABC_DF42,
                               {11'h10F,18'd0}, 29'h0000_0105 };
      bit          ide[6] = '{0, 0, 1, 1, 0, 1};
      bit          acc[6] = '{1, 0, 1, 0, 1, 0};
      for (int i = 0; i < 6; i++) begin
        f = rnd_frame(); f.id = ids[i]; f.ide = ide[i]; f.rtr = 0;
        load_tx(0, f); bus.apb_write(CMD, 32'h1); wait_txdone(0); #20us;
        get_rx(1, g, ok);
        if (ok != acc[i]) fail($sformatf("T6 filter case %0d: accepted=%0d exp %0d", i, ok, acc[i]));
      end
    end
    busb.apb_write(AFC, 32'h0);

    // ------------------------------------------------ T7 ACK error -> error passive
    busb.apb_write(CTRL, 32'h1);                 // B offline: nobody ACKs
    bus.apb_write(INT_STAT, 32'hFF);
    bus.apb_write(INT_EN, 32'h20);
    f = rnd_frame(); f.ide = 0; f.rtr = 0; f.dlc = 1; f.id = {11'h055, 18'd0};
    load_tx(0, f); bus.apb_write(CMD, 32'h1);
    #3ms;
    bus.apb_read(ERRCNT, ec);
    if (ec[8:0] != 9'd128) fail($sformatf("T7 TEC=%0d exp 128 (passive, ACK errors stop counting)", ec[8:0]));
    bus.apb_check(STATUS, 32'h3021, 32'h7061, "T7 EPASS, LEC=ACK, TXREQ still set");
    if (a_irq !== 1'b1) fail("T7 EPASS interrupt");
    online(1);                                   // B joins and ACKs
    wait_txdone(0, 5000);
    #20us;
    bus.apb_read(ERRCNT, ec);
    if (ec[8:0] != 9'd127) fail($sformatf("T7 TEC=%0d exp 127 after success", ec[8:0]));
    while (1) begin get_rx(1, g, ok); if (!ok) break; end   // drain B
    bus.apb_write(INT_EN, 32'h0);
    // recover A to error-active through 127 successful frames would take long: reset it
    bus.apb_write(CTRL, 32'h1);

    // ------------------------------------------------ T8 loopback on A (bus untouched)
    bus.apb_write(CTRL, 32'h1);
    bus.apb_write(CMD, 32'h8);
    bus.apb_write(CTRL, 32'h4);                  // LBK
    #20us;
    f = rnd_frame();
    begin
      int mon0; mon0 = u_mon.frames.size();
      load_tx(0, f); bus.apb_write(CMD, 32'h1); wait_txdone(0); #5us;
      for (int j = (f.rtr ? 0 : (f.dlc > 8 ? 8 : f.dlc)); j < 8; j++) f.data[j] = 0;
      get_rx(0, g, ok); if (!ok || !same(f, g)) fail({"T8 loopback ", fstr(f)});
      if (u_mon.frames.size() != mon0) fail("T8 loopback frame leaked onto the bus");
    end

    // ------------------------------------------------ T9 bit error injection
    // fresh A (TEC=0) via reset of the error counters is not possible by SW;
    // A is error-passive from T7, so use B as transmitter here.
    bus.apb_write(CTRL, 32'h0);
    #20us;
    busb.apb_write(INT_STAT, 32'hFF);
    f = rnd_frame(); f.ide = 0; f.rtr = 0; f.dlc = 2; f.id = {11'h321, 18'd0};
    load_tx(1, f);
    fork
      busb.apb_write(CMD, 32'h1);
      inject_crcdel(f, 1000ns);
    join
    wait_txdone(1);
    #20us;
    busb.apb_check(INT_STAT, 32'h12, 32'h12, "T9 B ERR then TXOK");
    busb.apb_check(STATUS, 32'h2000, 32'h7000, "T9 B LEC=FORM (dominant CRC delimiter)");
    busb.apb_read(ERRCNT, ec);
    if (ec[8:0] != 9'd7) fail($sformatf("T9 B TEC=%0d exp 7 (+8 -1)", ec[8:0]));
    for (int j = 2; j < 8; j++) f.data[j] = 0;
    get_rx(0, g, ok); if (!ok || !same(f, g)) fail("T9 A did not get the retransmitted frame");
    get_rx(0, g, ok); if (ok) fail("T9 A stored the corrupted frame");

    // ------------------------------------------------ T10 bus-off and recovery (B)
    busb.apb_write(INT_STAT, 32'hFF);
    busb.apb_write(CMD, 32'h1);                  // same frame, corrupt every attempt
    for (int i = 0; i < 40; i++) begin
      busb.apb_read(STATUS, st);
      if (st[6]) break;
      inject_crcdel(f, 1000ns);
    end
    busb.apb_check(STATUS, 32'h40, 32'h41, "T10 B bus-off, TXREQ cleared");
    busb.apb_check(INT_STAT, 32'h44, 32'h44, "T10 BOFF + TXFAIL");
    if (b_tx !== 1'b1) fail("T10 bus-off node drives dominant");
    #1500us;                                     // 128 x 11 recessive bits
    busb.apb_check(STATUS, 32'h08, 32'h68, "T10 B recovered, idle, error active");
    busb.apb_check(ERRCNT, 32'h0, 32'h00FF01FF, "T10 counters cleared");

    // ------------------------------------------------ T11 abort / one-shot
    bus.apb_write(CTRL, 32'h1);                  // A offline -> B gets no ACK
    busb.apb_write(INT_STAT, 32'hFF);
    busb.apb_write(CTRL, 32'h10);                // ONESHOT
    #20us;
    load_tx(1, f); busb.apb_write(CMD, 32'h1);
    #400us;
    busb.apb_check(STATUS, 32'h0, 32'h1, "T11 one-shot: TXREQ cleared after ACK error");
    busb.apb_check(INT_STAT, 32'h14, 32'h16, "T11 one-shot: TXFAIL + ERR, no TXOK");
    busb.apb_write(CTRL, 32'h0);
    busb.apb_write(INT_STAT, 32'hFF);
    busb.apb_write(CMD, 32'h1);                  // retries forever (no ACK)
    #300us;
    busb.apb_write(CMD, 32'h2);                  // abort -> after current attempt
    #400us;
    busb.apb_check(STATUS, 32'h0, 32'h1, "T11 abort cleared TXREQ");
    busb.apb_check(INT_STAT, 32'h04, 32'h06, "T11 abort TXFAIL");

    $display("frames checked end-to-end: %0d, monitor ok=%0d bad=%0d", n_frames, u_mon.n_ok, u_mon.n_bad);
    bus.err_cnt += busb.err_cnt;
    bus.chk_cnt += busb.chk_cnt;
    bus.err_cnt += u_chk_a.n_fail + u_chk_b.n_fail;
    $display("APB4 checker: A xfer=%0d fail=%0d, B xfer=%0d fail=%0d", u_chk_a.n_xfer, u_chk_a.n_fail, u_chk_b.n_xfer, u_chk_b.n_fail);
    bus.report("apb_can");
    $finish;
  end

  initial begin
    #200ms;
    $display("TB_RESULT: FAIL apb_can global timeout");
    $finish;
  end
endmodule
