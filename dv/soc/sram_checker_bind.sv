// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Bind to wrapper signals that are directly wired to each memory bank's pins.
bind soc_mem sram_proto_checker #(.AW($clog2(WORDS)), .READ_LATENCY(SYNC_PAIR),
 .READ_ONLY(READ_ONLY), .INIT_HEX(INIT_HEX), .INIT_WORDS(WORDS)) sram_check (
 .clk(clk), .reset(1'b0), .en(en), .wr(|wstrb), .addr(addr[$clog2(WORDS)+1:2]),
 .wdata(wdata), .rdata(rdata), .be(wstrb));

module sram_bank_check_bind #(parameter integer WORDS=32768, BANK_WORDS=8192,
 parameter READ_ONLY=0, INIT_HEX="") (
 input wire clk, en, input wire [31:0] addr, wdata, input wire [3:0] wstrb,
 input wire [31:0] q [0:WORDS/BANK_WORDS-1]);
 localparam integer AW=$clog2(BANK_WORDS), IW=$clog2(WORDS), N=WORDS/BANK_WORDS;
 wire [IW-1:0] idx=addr[IW+1:2];
 for(genvar b=0;b<N;b=b+1) begin : bank
   wire sel=(N==1) || ((idx >> AW)==b);
   wire wr=|wstrb;
   wire ceb=~(sel & en & (!wr || !READ_ONLY));
   sram_proto_checker #(.AW(AW), .BEW(32), .EN_ACTIVE(0), .WR_ACTIVE(0), .BE_ACTIVE(0),
     .READ_LATENCY(1), .READ_ONLY(READ_ONLY), .INIT_HEX(INIT_HEX), .INIT_ZERO(1),
     .INIT_WORDS(WORDS), .INIT_OFFSET(b*BANK_WORDS)) check_bank (
     .clk(clk),.reset(1'b0),.en(ceb),.wr(~wr),.addr(idx[AW-1:0]),
     .wdata(wdata),.rdata(q[b]),.be(~{{8{wstrb[3]}},{8{wstrb[2]}},{8{wstrb[1]}},{8{wstrb[0]}}}));
 end
endmodule
bind soc_mem_t28 sram_bank_check_bind #(.WORDS(WORDS),.BANK_WORDS(BANK_WORDS),
 .READ_ONLY(READ_ONLY),.INIT_HEX(INIT_HEX)) sram_check_banks (
 .clk(clk),.en(en),.addr(addr),.wdata(wdata),.wstrb(wstrb),.q(q));
// Observe the actual pins too; the wrapper-bound shadow above supplies preload
// knowledge, which is not available as a parameter inside the cell models.
bind magpie_spram_model sram_proto_checker #(.AW(AW),.DW(DW),.BEW(DW),
 .EN_ACTIVE(0),.WR_ACTIVE(0),.BE_ACTIVE(0),.READ_LATENCY(1)) sram_pin_check (
 .clk(CLK),.reset(1'b0),.en(CEB),.wr(WEB),.addr(A),.wdata(D),.be(BWEB),.rdata(Q));
bind magpie_sprom_model sram_proto_checker #(.AW(AW),.DW(32),.BEW(1),
 .EN_ACTIVE(0),.WR_ACTIVE(0),.READ_LATENCY(1),.READ_ONLY(1)) sram_pin_check (
 .clk(CLK),.reset(1'b0),.en(CEB),.wr(1'b1),.addr(A),.wdata(32'b0),.be(1'b0),.rdata(Q));
