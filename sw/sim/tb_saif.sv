// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// -----------------------------------------------------------------------------
// tb_saif.sv -- minimal SoC testbench for RTL activity (SAIF) capture.
//   DUT instance: tb_saif.dut (magpie_m1b_soc_top)
//   +half_ns=<real>      half clock period in ns (default 1.0 -> 500 MHz)
//   +saif=<file>         SAIF output (default activity.saif)
//   +saif_start=<n>      cycle (after reset release) where recording starts
//   +saif_cycles=<n>     window length in cycles (default 50000 = 100 us @ 500 MHz)
// Pins: UART RX idle, gpio_i[0] = gpio_o[8], SPI/I2C idle-high, CAN tx->rx.
// The run ends at the end of the window, or earlier on the firmware's
// PASS/FAIL mailbox write (then the window is shorter; the log says so).
// `define MAGPIE_SOC_T28MEM selects MEM_READ_LATENCY=1 (sync-read memories).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
`ifdef MAGPIE_SOC_T28MEM
 `define MEM_LAT 1
 `define SIG dut.g_tmem.u_sram.g_bank[3].g_ram.u_cell.mem[32764-24576]
`else
 `define MEM_LAT 0
 `define SIG dut.g_bmem.u_sram.mem[32764]
`endif
module tb_saif;
  real    half_ns = 1.0;
  reg     clk = 0, por_n = 0;
  integer cycles = 0, start = 5000, ncyc = 50000;
  reg     recording = 0;
  string  saif = "activity.saif";
  wire        tx, tdo, trap, scl_o, scl_oe, sda_o, sda_oe, can_tx;
  wire [31:0] gpio_o, gpio_oe, pc, instr;
  wire [2:0]  cause;
  wire sck, sck_oe, mosi, mosi_oe, miso_o, miso_oe, cs_oe;
  wire [3:0] cs;

  initial begin
    void'($value$plusargs("half_ns=%f", half_ns));
    void'($value$plusargs("saif=%s", saif));
    void'($value$plusargs("saif_start=%d", start));
    void'($value$plusargs("saif_cycles=%d", ncyc));
    $display("TB_SAIF clk=%0.1f MHz window=[%0d,+%0d) file=%s", 1000.0/(2*half_ns), start, ncyc, saif);
    `SIG = 0;
    repeat (10) @(posedge clk);
    por_n <= 1;
  end
  always #(half_ns) clk = ~clk;

  magpie_m1b_soc_top #(.ROM_HEX("rom.hex"), .MEM_READ_LATENCY(`MEM_LAT)) dut (
    .clk(clk), .por_n(por_n), .tck(1'b0), .tms(1'b1), .tdi(1'b0), .tdo(tdo),
    .uart_tx_o(tx), .uart_rx_i(1'b1),
    .gpio_i({31'b0, gpio_o[8]}), .gpio_o(gpio_o), .gpio_oe(gpio_oe),
    .spi_sck_o(sck), .spi_sck_oe(sck_oe), .spi_sck_i(sck), .spi_mosi_o(mosi), .spi_mosi_oe(mosi_oe),
    .spi_mosi_i(mosi), .spi_miso_o(miso_o), .spi_miso_oe(miso_oe), .spi_miso_i(1'b1),
    .spi_cs_n_o(cs), .spi_cs_n_oe(cs_oe), .spi_cs_n_i(1'b1),
    .i2c_scl_o(scl_o), .i2c_scl_oe(scl_oe), .i2c_scl_i(~scl_oe), .i2c_sda_o(sda_o), .i2c_sda_oe(sda_oe),
    .i2c_sda_i(~sda_oe), .can_tx_o(can_tx), .can_rx_i(can_tx),
    .trap(trap), .rst_cause(cause), .dbg_pc(pc), .dbg_instr(instr));

  // CPU activity in the window (core signals sampled on the SoC clock; while
  // the CPU clock is gated nothing in the core moves, so only clk_en cycles count)
  integer st_clken = 0, st_ret = 0, st_mem = 0, st_fetch = 0, st_haz = 0, st_any = 0;
  always @(posedge clk) if (recording && dut.cpu_clk_en) begin
    st_clken <= st_clken + 1;
    if (dut.u_cpu.u_core.wb_instr_retired && !dut.u_cpu.u_core.core_mem_stall) st_ret <= st_ret + 1;
    if (dut.u_cpu.u_core.core_mem_stall) st_mem   <= st_mem + 1;
    if (dut.u_cpu.u_core.fetch_stall)    st_fetch <= st_fetch + 1;
    if (dut.u_cpu.u_core.stall)          st_haz   <= st_haz + 1;
    if (dut.u_cpu.u_core.any_stall)      st_any   <= st_any + 1;
  end

  task automatic finish_window(input string why);
    if (recording) begin
      $display("CPU_STATS window=%0d clk_en=%0d retired=%0d ipc=%0.3f any_stall=%0d mem_stall=%0d fetch_stall=%0d hazard_stall=%0d",
               cycles - start, st_clken, st_ret, st_ret * 1.0 / (cycles - start), st_any, st_mem, st_fetch, st_haz);
      $toggle_stop;
      $toggle_report(saif, 1.0e-12, "tb_saif.dut");
      $display("SAIF_WRITTEN file=%s cycles=%0d (%0.2f us) reason=%s", saif, cycles - start,
               (cycles - start) * 2.0 * half_ns / 1000.0, why);
    end
    $finish;
  endtask

  always @(posedge clk) if (por_n) begin
    cycles <= cycles + 1;
    if (cycles == start) begin
      $set_gate_level_monitoring("rtl_on");
      $set_toggle_region(tb_saif.dut);
      $toggle_start;
      recording <= 1;
      $display("SAIF_START cycle=%0d pc=%h", cycles, pc);
    end
    if (recording && cycles == start + ncyc) finish_window("window_end");
    if (`SIG === 32'h600d600d) begin
      $display("RESULT PASS cycles=%0d", cycles);
      finish_window("firmware_pass");
    end
    if (`SIG[31:16] === 16'hbad0) begin
      $display("RESULT FAIL cycles=%0d signature=%h", cycles, `SIG);
      finish_window("firmware_fail");
    end
    if (cycles >= 2000000) begin $display("RESULT TIMEOUT"); finish_window("timeout"); end
  end
endmodule
