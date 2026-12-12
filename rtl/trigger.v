// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// trigger.v -- m1b copy of rtl/trigger.v (module trigger, M1B P2.0 P1.6 step 5)
// ADR-0022 RISC-V debug trigger module
// -----------------------------------------------------------------------------
// Four mcontrol6 triggers:
//   trigger 0..1 : execute address match
//   trigger 2..3 : load/store address match
//
// Supported fields are intentionally small and WARL-filtered:
//   type=6, match=0 exact, action=1 debug, m=1, chain=0, select=0 address.
//   mcontrol6.hit0 is set when the trigger fires and is writable for clear.
// =============================================================================

`include "def.vh"

module trigger #(parameter integer TRIGGER_EARLY = 0) (
    input             clk,
    input             resetn,

    input      [11:0] csr_raddr,
    output reg [31:0] csr_rdata,
    input             csr_we,
    input      [11:0] csr_waddr,
    input      [31:0] csr_wdata,

    input      [11:0] debug_csr_raddr,
    output reg [31:0] debug_csr_rdata,
    input             debug_csr_we,
    input      [11:0] debug_csr_waddr,
    input      [31:0] debug_csr_wdata,

    input             ex_valid,
    input      [31:0] ex_pc,
    input             ex_is_16bit,
    output            ex_trigger_hit,
    output     [ 1:0] ex_trigger_idx,

    input             mem_valid,
    input             mem_cancel, // redirect cancels suppression-state updates
    input             mem_is_load,
    input             mem_is_store,
    input      [31:0] mem_addr,
    input      [ 2:0] mem_size,
    output            mem_trigger_hit,
    output     [ 1:0] mem_trigger_idx,
    output            mem_trigger_is_load,
    output            mem_trigger_is_store,

    input             fire_valid,
    input      [ 1:0] fire_idx,
    // In early mode mem_addr supplies the base. Otherwise it is the final address.
    input      [31:0] mem_offset
);
    localparam [31:0] TINFO_MCONTROL6 = 32'h0000_0040;
    localparam [31:0] TYPE_MCONTROL6  = 32'h6000_0000;

    reg [1:0]  tselect_r;
    reg [31:0] tdata1_r [0:3];
    reg [31:0] tdata2_r [0:3];
    reg [3:0]  suppress_r;


    function [31:0] legal_tdata1;
        input [31:0] wdata;
        input [1:0]  idx;
        input        cur_hit0;
        reg          want_type6;
        reg          exec_slot;
        reg          data_slot;
        reg          en_action_debug;
        reg          en_m;
        reg          want_exec;
        reg          want_load;
        reg          want_store;
        begin
            want_type6      = (wdata[31:28] == 4'h6);
            exec_slot       = (idx < 2'd2);
            data_slot       = !exec_slot;
            en_action_debug = (wdata[15:12] == 4'h1);
            en_m            = wdata[6];
            want_exec       = exec_slot && wdata[2];
            want_load       = data_slot && wdata[0];
            want_store      = data_slot && wdata[1];

            if (!want_type6) begin
                legal_tdata1 = 32'h0;
            end else begin
                legal_tdata1 = TYPE_MCONTROL6;
                legal_tdata1[27]    = wdata[27];      // dmode
                legal_tdata1[22]    = wdata[22] | cur_hit0;
                legal_tdata1[18:16] = wdata[18:16];   // size
                legal_tdata1[15:12] = en_action_debug ? 4'h1 : 4'h0;
                legal_tdata1[10:7]  = 4'h0;           // exact only
                legal_tdata1[6]     = en_m;
                legal_tdata1[2]     = want_exec;
                legal_tdata1[1]     = want_store;
                legal_tdata1[0]     = want_load;
            end
        end
    endfunction

    // Pass the register value explicitly. A constant slot index alone
    // leaves continuous calls insensitive to configuration writes in Icarus.
    function slot_enabled;
        input [31:0] cfg;
        begin
            slot_enabled = (cfg[31:28] == 4'h6) && (cfg[15:12] == 4'h1) &&
                           (cfg[10:7] == 4'h0) && cfg[6];
        end
    endfunction

    function size_match;
        input [2:0] cfg_size;
        input [2:0] actual_size;
        begin
            size_match = (cfg_size == 3'd0) || (cfg_size == actual_size);
        end
    endfunction

    // M1A lint fix (Spyglass W122, same class as pmp.v): module state is passed as
    // explicit function inputs so every read is visible to @* sensitivity inference.
    wire [31:0] trig_tdata1_sel = tdata1_r[tselect_r];
    wire [31:0] trig_tdata2_sel = tdata2_r[tselect_r];

    function [31:0] read_csr;
        input [11:0] addr;
        input [ 1:0] tsel;
        input [31:0] td1_sel;
        input [31:0] td2_sel;
        begin
            case (addr)
                `CSR_TSELECT: read_csr = {30'h0, tsel};
                `CSR_TDATA1 : read_csr = td1_sel;
                `CSR_TDATA2 : read_csr = td2_sel;
                `CSR_TINFO  : read_csr = TINFO_MCONTROL6;
                default     : read_csr = 32'h0;
            endcase
        end
    endfunction

    wire [2:0] ex_size = ex_is_16bit ? 3'd2 : 3'd3;

    wire ex_hit0 = ex_valid && slot_enabled(tdata1_r[0]) && tdata1_r[0][2] &&
                   !suppress_r[0] && size_match(tdata1_r[0][18:16], ex_size) &&
                   (ex_pc == tdata2_r[0]);
    wire ex_hit1 = ex_valid && slot_enabled(tdata1_r[1]) && tdata1_r[1][2] &&
                   !suppress_r[1] && size_match(tdata1_r[1][18:16], ex_size) &&
                   (ex_pc == tdata2_r[1]);
    assign ex_trigger_hit = ex_hit0 | ex_hit1;
    assign ex_trigger_idx = ex_hit0 ? 2'd0 : 2'd1;

    // Compare (base + offset) mod 2^32 against target without waiting
    // for carry propagation. A matching sum requires carry_in = a^b^t.
    // Equal input bits force carry_out to their value. Unequal bits
    // propagate carry_in, which must then equal ~t. Check all bits at once.
    function automatic addr_match;
        input [31:0] base, offset, target;
        reg [30:0] carry;
        begin
            carry = (base[30:0] & offset[30:0]) |
                    ((base[30:0] | offset[30:0]) & ~target[30:0]);
            addr_match = TRIGGER_EARLY != 0 ?
                ((base ^ offset ^ target) == {carry, 1'b0}) : (base == target);
        end
    endfunction
    wire match2 = addr_match(mem_addr, mem_offset, tdata2_r[2]);
    wire match3 = addr_match(mem_addr, mem_offset, tdata2_r[3]);

    wire mem_hit2_ld = mem_valid && mem_is_load && slot_enabled(tdata1_r[2]) && tdata1_r[2][0] &&
                       !suppress_r[2] && size_match(tdata1_r[2][18:16], mem_size) &&
                       match2;
    wire mem_hit2_st = mem_valid && mem_is_store && slot_enabled(tdata1_r[2]) && tdata1_r[2][1] &&
                       !suppress_r[2] && size_match(tdata1_r[2][18:16], mem_size) &&
                       match2;
    wire mem_hit3_ld = mem_valid && mem_is_load && slot_enabled(tdata1_r[3]) && tdata1_r[3][0] &&
                       !suppress_r[3] && size_match(tdata1_r[3][18:16], mem_size) &&
                       match3;
    wire mem_hit3_st = mem_valid && mem_is_store && slot_enabled(tdata1_r[3]) && tdata1_r[3][1] &&
                       !suppress_r[3] && size_match(tdata1_r[3][18:16], mem_size) &&
                       match3;

    assign mem_trigger_hit      = mem_hit2_ld | mem_hit2_st | mem_hit3_ld | mem_hit3_st;
    assign mem_trigger_idx      = (mem_hit2_ld | mem_hit2_st) ? 2'd2 : 2'd3;
    assign mem_trigger_is_load  = mem_hit2_ld | mem_hit3_ld;
    assign mem_trigger_is_store = mem_hit2_st | mem_hit3_st;

    always @* begin
        // m1b: no write-to-read bypass. The CSR instruction reads and writes in the same X cycle,
        // so the bypass would return the instruction's own new value (and form a combinational
        // loop through csr_old_val), as csr.v WRITE_READ_BYPASS = 0.
        csr_rdata = read_csr(csr_raddr, tselect_r, trig_tdata1_sel, trig_tdata2_sel);
    end

    always @* begin
        debug_csr_rdata = read_csr(debug_csr_raddr, tselect_r, trig_tdata1_sel, trig_tdata2_sel);
        // v1.4 timing: no write-through. The DM discards acc_rdata for write commands (dm.v AC_RUN, !ac_write_r
        // only), and the write-then-read bypass put dm_acc_regno -> dm_acc_rdata on a 0.115 ns I2O budget.
    end

    // Arbitrate per CSR. Two writes to different addresses both take
    // effect using the pre-edge selector. Invalid selectors are ignored.
    wire sel_wr = csr_we && csr_waddr == `CSR_TSELECT && csr_wdata[31:2] == 0;
    wire dbg_sel_wr = debug_csr_we && debug_csr_waddr == `CSR_TSELECT &&
                      debug_csr_wdata[31:2] == 0;
    wire wr1 = csr_we && csr_waddr == `CSR_TDATA1;
    wire wr2 = csr_we && csr_waddr == `CSR_TDATA2;
    wire dbg_wr1 = debug_csr_we && debug_csr_waddr == `CSR_TDATA1;
    wire dbg_wr2 = debug_csr_we && debug_csr_waddr == `CSR_TDATA2;
    wire [31:0] data1 = dbg_wr1 ? debug_csr_wdata : csr_wdata;
    wire [31:0] data2 = dbg_wr2 ? debug_csr_wdata : csr_wdata;
    wire [31:0] legal_data1 = legal_tdata1(data1, tselect_r, 1'b0);
    wire clear_write = wr2 || dbg_wr2 || (wr1 && csr_wdata[31:28] != 4'h6) ||
                       (dbg_wr1 && debug_csr_wdata[31:28] != 4'h6);
    wire [3:0] moved = {mem_valid && !mem_cancel && !match3,
                        mem_valid && !mem_cancel && !match2,
                        ex_valid && ex_pc != tdata2_r[1],
                        ex_valid && ex_pc != tdata2_r[0]};

    always @(posedge clk) begin
        if (!resetn) tselect_r <= 2'd0;
        else if (dbg_sel_wr) tselect_r <= debug_csr_wdata[1:0];
        else if (sel_wr) tselect_r <= csr_wdata[1:0];
    end

    generate for (genvar i = 0; i < 4; i = i + 1) begin : g_slot
        wire selected = tselect_r == i;
        wire fired = fire_valid && fire_idx == i;
        wire update1 = selected && (wr1 || dbg_wr1);
        // A hit wins over a simultaneous clear, including bit 22 of a
        // newly written TDATA1. Preserve all other bits of that write.
        always @(posedge clk) begin
            if (!resetn) begin
                tdata1_r[i] <= 32'b0;
                tdata2_r[i] <= 32'b0;
                suppress_r[i] <= 1'b0;
            end else begin
                if (update1 || fired)
                    tdata1_r[i] <= (update1 ? legal_data1 : tdata1_r[i]) |
                                   (fired ? 32'h0040_0000 : 32'b0);
                if (selected && (wr2 || dbg_wr2))
                    tdata2_r[i] <= data2;
                if (fired)
                    suppress_r[i] <= 1'b1;
                else if (!slot_enabled(tdata1_r[i]) || moved[i] || (selected && clear_write))
                    suppress_r[i] <= 1'b0;
            end
        end
    end endgenerate
endmodule
