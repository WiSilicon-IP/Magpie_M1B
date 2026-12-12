// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// Behavioural stand-ins with the same pins as the 28 nm compiler macros used
// by soc_mem_t28 (simulation / FPGA inference only; the ASIC build selects the
// real macros with `define MAGPIE_T28_MACROS).
//
// magpie_spram_model  ~ single-port SRAM macro pins (SRAM_BANK, 8192x32)
//   CLK rising edge samples CEB/WEB/A/D/BWEB (CEB, WEB, BWEB active low)
//   read : CEB=0, WEB=1 -> Q = mem[A] after the edge, held until the next read
//   write: CEB=0, WEB=0 -> mem[A][i] <= D[i] where BWEB[i]=0; Q unchanged
//   AWT / SLP / SD : test / sleep / shut-down, tied 0 by the wrapper (ignored)
//
// magpie_sprom_model  ~ ROM macro pins (ROM_4K, 4096x32)
//   CLK/CEB/A -> Q next cycle; SLP tied 0, RTSEL/PTSEL/TRB tied 2'b01 (ignored)
// ---------------------------------------------------------------------------
`default_nettype none
module magpie_spram_model #(
    parameter integer WORDS = 8192,
    parameter integer AW    = 13,
    parameter integer DW    = 32
) (
    input  wire          CLK,
    input  wire          CEB,
    input  wire          WEB,
    input  wire [AW-1:0] A,
    input  wire [DW-1:0] D,
    input  wire [DW-1:0] BWEB,
    input  wire          AWT,
    input  wire          SLP,
    input  wire          SD,
    output reg  [DW-1:0] Q
);
    reg [DW-1:0] mem [0:WORDS-1];
    integer i;

    always @(posedge CLK) begin
        if (!CEB) begin
            if (!WEB) begin
                for (i = 0; i < DW; i = i + 1)
                    if (!BWEB[i]) mem[A][i] <= D[i];
            end else begin
                Q <= mem[A];
            end
        end
    end
endmodule

module magpie_sprom_model #(
    parameter integer WORDS = 4096,
    parameter integer AW    = 12,
    parameter integer DW    = 32
) (
    input  wire          CLK,
    input  wire          CEB,
    input  wire [AW-1:0] A,
    input  wire          SLP,
    input  wire [1:0]    RTSEL,
    input  wire [1:0]    PTSEL,
    input  wire [1:0]    TRB,
    output reg  [DW-1:0] Q
);
    reg [DW-1:0] mem [0:WORDS-1];
    always @(posedge CLK)
        if (!CEB) Q <= mem[A];
endmodule
`default_nettype wire
