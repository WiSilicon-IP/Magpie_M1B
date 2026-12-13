// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
`timescale 1ns/1ps
// MAGPIE_SOC_T28MEM: build the SoC with MEM_READ_LATENCY=1 (ip/sys/soc_mem banked
// sync-read memories) instead of the behavioural soc_mem. SRAM word i lives in
// bank i/8192; the TB only touches words in bank 0 (data) and bank 3 (signature).
`ifdef MAGPIE_SOC_T28MEM
 `define MEM_LAT 1
 `define SRAM_HI(i) dut.g_tmem.u_sram.g_bank[3].g_ram.u_cell.mem[(i)-24576]
 `define SRAM_LO(i) dut.g_tmem.u_sram.g_bank[0].g_ram.u_cell.mem[i]
`else
 `define MEM_LAT 0
 `define SRAM_HI(i) dut.g_bmem.u_sram.mem[i]
 `define SRAM_LO(i) dut.g_bmem.u_sram.mem[i]
`endif
module tb_magpie_soc;
 reg clk=0, por_n=0;
 always #5 clk=~clk;
 wire tx, tdo, trap; wire [31:0] gpio_o, gpio_oe, pc, instr; wire [2:0] cause;
 wire [31:0] gpio_i = {31'b0,gpio_o[8]};
 wire sck, sck_oe, mosi, mosi_oe, miso_o, miso_oe, cs_oe, slave_miso, slave_miso_en;
 wire [3:0] cs;
 wire scl_o, scl_oe, sda_o, sda_oe, slave_scl_low, slave_sda_low, can_tx;
 wire scl = ~(scl_oe | slave_scl_low), sda = ~(sda_oe | slave_sda_low);
 spi_slave_bfm spi_slave(.sck(sck), .cs_n(cs[0]), .mosi(mosi), .miso(slave_miso), .miso_en(slave_miso_en));
 i2c_slave_bfm i2c_slave(.scl(scl), .sda(sda), .scl_low(slave_scl_low), .sda_low(slave_sda_low));
 initial spi_slave.txq.push_back(32'h3c);
 magpie_m1b_soc_top #(.ROM_HEX("rom.hex"),
`ifdef M1B_DCLS
    .LOCKSTEP(1),
`endif
`ifdef M1B_DCLS_OPT
    .RF_LATCH(1), .IBUF_LATCH(1), .Y_CARRY_SELECT(1), .PIPELINED_BTB(1),
    .MUL_FAST_WB(1), .IBUF_SPARSE(1), .DBG_PARALLEL(1), .INSTRET_FAST(1),
    .TRIGGER_EARLY(1), .STALL_PARALLEL(1),
`endif
`ifdef M1B_DUAL
    .ISSUE_WIDTH(2),
`endif
`ifdef M1B_FETCH64
    .FETCH64(1), .BUS_ERR_EN(1),
`ifdef M1B_SPLIT
    .MEM_READ_LATENCY(0)
`else
    .MEM_READ_LATENCY(1), .MEM_FASTPATH(1), .FASTPATH_FETCH_REG(0)
`endif
`else
    .MEM_READ_LATENCY(`MEM_LAT)
`endif
 ) dut (.clk(clk),.por_n(por_n),.tck(1'b0),.tms(1'b1),.tdi(1'b0),.tdo(tdo),.uart_tx_o(tx),.uart_rx_i(1'b1),.gpio_i(gpio_i),.gpio_o(gpio_o),.gpio_oe(gpio_oe),.spi_sck_o(sck),.spi_sck_oe(sck_oe),.spi_sck_i(sck),.spi_mosi_o(mosi),.spi_mosi_oe(mosi_oe),.spi_mosi_i(mosi),.spi_miso_o(miso_o),.spi_miso_oe(miso_oe),.spi_miso_i(slave_miso_en ? slave_miso : 1'b1),.spi_cs_n_o(cs),.spi_cs_n_oe(cs_oe),.spi_cs_n_i(cs[0]),.i2c_scl_o(scl_o),.i2c_scl_oe(scl_oe),.i2c_scl_i(scl),.i2c_sda_o(sda_o),.i2c_sda_oe(sda_oe),.i2c_sda_i(sda),.can_tx_o(can_tx),.can_rx_i(can_tx),.trap(trap),.rst_cause(cause),.dbg_pc(pc),.dbg_instr(instr),.ext_safety_req_i(gpio_o[30] & gpio_oe[30]),.test_mode_i(gpio_o[31] & gpio_oe[31]));
 integer cycles=0, wdt_seen=0, gpio_seen=0, gated_cycles=0, gated_edges=0;
 always @(posedge dut.cpu_clk) if (dut.core_wfi && !dut.cpu_clk_en) gated_edges = gated_edges+1; string name, uart_text=""; reg [7:0] ch; integer i;
 initial begin
   if (!$value$plusargs("test=%s",name)) name="unknown";
   `SRAM_HI(32765)=0; `SRAM_HI(32764)=0;
   repeat(10) @(posedge clk); por_n <= 1;
 end
 // Firmware programs BAUD=3: 16 oversampling ticks, four clocks per tick.
 initial forever begin
   @(negedge tx); repeat(32) @(posedge clk);
   if (tx===1'b0) begin
     for(i=0;i<8;i=i+1) begin repeat(64) @(posedge clk); ch[i]=tx; end
     repeat(64) @(posedge clk);
     if(tx===1'b1) begin uart_text={uart_text,string'(ch)}; $display("UART_BYTE %02x",ch); end
     else $display("UART_FRAMING_ERROR");
   end
 end
 always @(posedge clk) if(por_n) begin
   cycles <= cycles+1;
   if (dut.core_wfi && !dut.cpu_clk_en) gated_cycles <= gated_cycles+1;
   if(cause[1] && !wdt_seen) begin wdt_seen <= 1; $display("WDT_RESET_CAUSE cycles=%0d cause=%h",cycles,cause); end
   if(gpio_o == 32'ha5 && gpio_oe == 32'h55) gpio_seen <= 1;
   if (dut.d_rvalid && dut.d_rready && dut.d_rresp != 0) $display("AXI_READ_ERROR cycles=%0d resp=%0d addr=%h",cycles,dut.d_rresp,dut.d_araddr);
   if (dut.d_bvalid && dut.d_bready && dut.d_bresp != 0) $display("AXI_WRITE_ERROR cycles=%0d resp=%0d",cycles,dut.d_bresp);
   if(`SRAM_HI(32764)[31:0] === 32'h600d600d) begin
     if(name=="uart_tx" && uart_text!="Magpie UART OK\n") $display("RESULT FAIL cycles=%0d detail=uart_mismatch",cycles);
     else if(name=="gpio" && !gpio_seen) $display("RESULT FAIL cycles=%0d detail=gpio_pins",cycles);
     else if(name=="wfi_clock" && (gated_cycles < 5 || gated_edges != 0)) $display("RESULT FAIL cycles=%0d detail=gated_clock gate_cycles=%0d edges=%0d",cycles,gated_cycles,gated_edges);
     else if(name=="wdt" && !wdt_seen) $display("RESULT FAIL cycles=%0d detail=no_wdt_reset",cycles);
     else if(name=="spi" && (spi_slave.rxq.size()!=1 || spi_slave.rxq[0]!=32'ha6 || !cs_oe || cs!=4'hf)) $display("RESULT FAIL cycles=%0d detail=spi_slave_or_cs",cycles);
     else if(name=="i2c" && (i2c_slave.n_wr<1 || i2c_slave.mem[8'h10]!=8'h5a || i2c_slave.n_rd<1)) $display("RESULT FAIL cycles=%0d detail=i2c_slave",cycles);
     else $display("RESULT PASS cycles=%0d",cycles);
     $finish;
   end
   if(`SRAM_HI(32764)[31:16] === 16'hbad0) begin $display("TRAP_CONTEXT cause=%h epc=%h count=%h irq_id=%h", `SRAM_LO(1),`SRAM_LO(2),`SRAM_LO(5),`SRAM_LO(7)); $display("RESULT FAIL cycles=%0d signature=%h pc=%h",cycles,`SRAM_HI(32764),pc); $finish; end
   if(cycles>=1000000) begin $display("RESULT TIMEOUT cycles=%0d pc=%h instr=%h cause=%h axi_err=%b",cycles,pc,instr,cause,dut.axi_err_unused); $finish; end
 end
`ifdef M1B_DCLS
 `define LS dut.g_lockstep.u_lockstep
 always @(posedge clk) if (dut.sys_rst_n && (`LS.divergence || `LS.guard_fault)) begin
    $display("DIVERGE %d pc=%h diff=%h saved=%h shadow=%h raw=%h",cycles,pc,`LS.diff,`LS.u_guard.saved,`LS.u_guard.checked_payload,`LS.u_guard.payload);
    $fatal(1,"unexpected DCLS disagreement");
 end
 `undef LS
`endif
endmodule
