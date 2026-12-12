// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// soc_mem.v -- behavioural word memory on the register bus (ROM or RAM)
// -----------------------------------------------------------------------------
// Simulation / FPGA model. For the 28 nm implementation the RAM is replaced by
// a memory-compiler macro wrapper with the same register-bus contract (physical
// line, flow/apr). READ_ONLY=1: writes return reg_err (-> AXI SLVERR).
// =============================================================================
module soc_mem #(
    parameter integer WORDS     = 4096,      // 16 KB
    parameter         READ_ONLY = 0,
    parameter         INIT_HEX  = ""
) (
    input  wire        clk,
    input  wire        en,
    input  wire [31:0] addr,
    input  wire [3:0]  wstrb,
    input  wire [31:0] wdata,
    output wire [31:0] rdata,
    output wire        err
);
    localparam integer IW = $clog2(WORDS);
    reg  [31:0] mem [0:WORDS-1];
    wire [IW-1:0] idx = addr[IW+1:2];
    wire        is_write = en && (wstrb != 4'b0000);

    initial begin
        if (INIT_HEX != "") $readmemh(INIT_HEX, mem);
    end

    assign rdata = mem[idx];
    assign err   = is_write && (READ_ONLY != 0);

    always @(posedge clk) begin
        if (is_write && (READ_ONLY == 0)) begin
            if (wstrb[0]) mem[idx][ 7: 0] <= wdata[ 7: 0];
            if (wstrb[1]) mem[idx][15: 8] <= wdata[15: 8];
            if (wstrb[2]) mem[idx][23:16] <= wdata[23:16];
            if (wstrb[3]) mem[idx][31:24] <= wdata[31:24];
        end
    end
endmodule
