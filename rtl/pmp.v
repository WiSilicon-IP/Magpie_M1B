// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
// Modifications Copyright (c) 2026 WiSilicon.
//
// Adapted for Magpie_M1 ADR-0024 from Ibex rtl/ibex_pmp.sv.
// m1b copy of rtl/pmp.v (module pmp, M1B P2.0 P1.6 step 3).
// Origin: adapted. Scope: RV32 M-mode PMP, no Smepmp/MSECCFG/debug bypass.

`ifndef MAGPIE_M1B_PMP_V
`define MAGPIE_M1B_PMP_V

module pmp #(
    parameter PMP_ENTRIES = 0,
    parameter PMP_GRANULARITY = 0
) (
    input      [32*8-1:0] pmp_addr_i,
    input      [ 8*8-1:0] pmp_cfg_i,
    input      [31:0]     req_addr_i,
    input                 req_exec_i,
    input                 req_write_i,
    input                 req_read_i,
    output wire           fault_o
);
    localparam [1:0] PMP_A_TOR   = 2'b01;
    localparam [1:0] PMP_A_NA4   = 2'b10;
    localparam [1:0] PMP_A_NAPOT = 2'b11;

    // M1A lint fix (Spyglass W122): pass the bus explicitly — a hierarchical read inside
    // a function is not inferred into @* sensitivity by all tools.
    function [31:0] addr_at;
        input [32*8-1:0] bus;
        input integer idx;
        begin
            addr_at = bus[idx*32 +: 32];
        end
    endfunction

    // pmpaddr holds physical address bits [33:2] (priv spec 3.7.1). All region
    // arithmetic is done in 34 bits so pmpaddr[31:30] are not dropped (FV-PMP-01).
    function napot_match;
        input [33:0] req_addr;
        input [31:0] pmp_addr;
        integer ones;
        integer i;
        reg [33:0] byte_mask;
        reg [33:0] base_addr;
        begin
            ones = 0;
            for (i = 0; i < 32; i = i + 1) begin
                if ((pmp_addr[i] == 1'b1) && (ones == i))
                    ones = i + 1;
            end
            if (ones >= 31)
                byte_mask = {34{1'b1}};
            else
                byte_mask = (34'h1 << (ones + 3)) - 34'h1;
            base_addr = {pmp_addr, 2'b00} & ~byte_mask;
            napot_match = ((req_addr & ~byte_mask) == base_addr);
        end
    endfunction

    // Match independently, then qualify only the first entry. An unlocked
    // match still masks higher-numbered locked regions in machine mode.
    wire [33:0] req_addr34 = {2'b00, req_addr_i};
    wire [7:0] deny;
    wire [7:0] hit;
    generate
        for (genvar r = 0; r < 8; r = r + 1) begin : g_entry
            wire [7:0] cfg = pmp_cfg_i[r*8 +: 8];
            wire [31:0] addr = addr_at(pmp_addr_i, r);
            wire [31:0] prev_addr;
            if (r == 0) assign prev_addr = 32'b0;
            else assign prev_addr = addr_at(pmp_addr_i, r-1);
            wire [33:0] tor_start = {prev_addr & ~((32'h1 << PMP_GRANULARITY) - 32'd1), 2'b00};
            wire perm_ok = (req_exec_i && cfg[2]) || (req_write_i && cfg[1]) ||
                           (req_read_i && cfg[0]);
            wire first;
            if (r == 0) assign first = 1'b1;
            else assign first = ~|hit[r-1:0];
            assign hit[r] = (r < PMP_ENTRIES) && ((cfg[4:3] == PMP_A_TOR && req_addr34 >= tor_start &&
                             req_addr34 < {addr, 2'b00}) ||
                            (cfg[4:3] == PMP_A_NA4 && req_addr34[33:2] == addr) ||
                            (cfg[4:3] == PMP_A_NAPOT && napot_match(req_addr34, addr)));
            assign deny[r] = first && hit[r] && cfg[7] && !perm_ok;
        end
    endgenerate
    assign fault_o = |deny;
endmodule

`endif
