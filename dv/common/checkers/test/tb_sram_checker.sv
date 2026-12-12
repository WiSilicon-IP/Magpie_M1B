// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
`timescale 1ns/1ps
module tb_sram_checker;
 reg clk=0, reset=0, en=0, wr=0;
 reg [3:0] addr=0; reg [7:0] wdata=0, rdata=0; reg [0:0] be=1;
 string testcase;
 always #5 clk=~clk;
 sram_proto_checker #(.AW(4),.DW(8),.BEW(1),.HAS_RESET(1)) dut(.*);
 initial begin
   if (!$value$plusargs("case=%s",testcase)) testcase="clean";
   @(negedge clk); en=1; wr=1; addr=3; wdata=8'h5a;
   if(testcase=="address") addr='x;
   if(testcase=="reset") reset=1;
   @(negedge clk); reset=0; en=1; wr=0; addr=3; rdata=8'h5a;
   if(testcase=="readx") rdata='x;
   if(testcase=="mismatch") rdata=8'h55;
   @(negedge clk); en=0;
   @(negedge clk); $finish;
 end
endmodule
