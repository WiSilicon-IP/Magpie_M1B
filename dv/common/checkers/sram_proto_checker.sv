// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Clock-edge checks only; this is not an analogue glitch or timing checker.
module sram_proto_checker #(
 parameter integer AW=8, DW=32, BEW=4, READ_LATENCY=1,
 parameter bit EN_ACTIVE=1, WR_ACTIVE=1, BE_ACTIVE=1,
 parameter bit HAS_RESET=0, RESET_ACTIVE=1, CHECK_INTEGRITY=1,
 parameter bit CHECK_STABLE=0, READ_ONLY=0, INIT_ZERO=0,
 parameter INIT_HEX="", parameter integer INIT_WORDS=(1<<AW), INIT_OFFSET=0
)(input wire clk, reset, en, wr, input wire [AW-1:0] addr,
  input wire [DW-1:0] wdata, rdata, input wire [BEW-1:0] be);
 localparam integer DEPTH=1<<AW;
 reg [DW-1:0] shadow [0:DEPTH-1];
 reg [DW-1:0] initbuf [0:INIT_WORDS-1];
 reg [DW-1:0] valid [0:DEPTH-1];
 reg [DW-1:0] expected, expected_mask;
 reg pending;
 integer i,j;
 longint unsigned accesses=0, reads=0, writes=0, partial_writes=0;
 initial begin
   pending=0; expected='0; expected_mask='0;
   for (i=0;i<DEPTH;i=i+1) begin shadow[i]='0; valid[i]='0; end
   if (INIT_HEX != "") begin
     for (i=0;i<INIT_WORDS;i=i+1) initbuf[i]= INIT_ZERO ? '0 : 'x;
     $readmemh(INIT_HEX,initbuf);
     for (i=0;i<DEPTH;i=i+1) begin
       shadow[i]=initbuf[i+INIT_OFFSET];
       for (j=0;j<DW;j=j+1) valid[i][j]=!$isunknown(initbuf[i+INIT_OFFSET][j]);
     end
   end
 end
 // Optional half-cycle sampled stability contract, only for interfaces that promise it.
 reg [AW+DW+BEW+1:0] half_sample;
 always @(negedge clk) half_sample <= {en,wr,addr,wdata,be};
 always @(posedge clk) begin
   if (HAS_RESET && reset === RESET_ACTIVE)
     assert (en !== EN_ACTIVE) else $error("SRAM_CHECK access during reset %m");
   if (CHECK_STABLE && en === EN_ACTIVE)
     assert (half_sample === {en,wr,addr,wdata,be}) else $error("SRAM_CHECK sampled input instability %m");
   if (READ_LATENCY > 0 && pending) begin
     assert (!$isunknown(rdata & expected_mask)) else $error("SRAM_CHECK read data X %m");
     if (CHECK_INTEGRITY)
       assert ((rdata & expected_mask) === (expected & expected_mask)) else $error("SRAM_CHECK read data mismatch %m");
   end
   if (READ_LATENCY > 0) pending=0;
   if (en === EN_ACTIVE) begin
     accesses++;
     assert (!$isunknown(addr)) else $error("SRAM_CHECK address X %m");
     assert (!$isunknown(wr)) else $error("SRAM_CHECK write enable X %m");
     if (wr === WR_ACTIVE) begin
       writes++;
       assert (!$isunknown(be)) else $error("SRAM_CHECK byte enable X %m");
       assert (!$isunknown(wdata)) else $error("SRAM_CHECK write data X %m addr=%h data=%h be=%h", addr,wdata,be);
       if (be !== {BEW{BE_ACTIVE}}) partial_writes++;
       if (!READ_ONLY && !$isunknown(addr) && !$isunknown(be))
         for (i=0;i<DW;i=i+1) if (be[i/(DW/BEW)] === BE_ACTIVE) begin
           shadow[addr][i]=wdata[i]; valid[addr][i]=!$isunknown(wdata[i]);
         end
     end else if (wr === !WR_ACTIVE) begin
       reads++;
       if (!$isunknown(addr)) begin
         if (READ_LATENCY == 0) begin
           assert (!$isunknown(rdata & valid[addr])) else $error("SRAM_CHECK read data X %m");
           if (CHECK_INTEGRITY)
             assert ((rdata & valid[addr]) === (shadow[addr] & valid[addr])) else $error("SRAM_CHECK read data mismatch %m");
         end else begin
           expected=shadow[addr]; expected_mask=valid[addr]; pending=|valid[addr];
         end
       end
     end
   end
 end
 cover property (@(posedge clk) en === EN_ACTIVE && wr === WR_ACTIVE);
 cover property (@(posedge clk) en === EN_ACTIVE && wr === !WR_ACTIVE);
 final $display("SRAM_CHECK_STATS %m accesses=%0d reads=%0d writes=%0d partial=%0d",accesses,reads,writes,partial_writes);
 initial if (DW%BEW != 0 || READ_LATENCY < 0 || READ_LATENCY > 1) $fatal(1,"SRAM_CHECK unsupported parameters");
endmodule
