// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
//
// fv_csr.sv — block-level proofs on rtl/csr.v (M1B P2.0 core) with every input free (any sequence of
// CSR-instruction writes, debug abstract writes, trap entry/exit, debug entry).
// Unbounded (k-induction) where the property is inductive.
//   B01 mtvec[1:0] == 0 (direct mode only)      B02 mepc[0] == 0, dpc[0] == 0
//   B03 mstatus.MPP == 2'b11, misa constant      B04 locked pmp entry is frozen
//   B05 pmpaddr[i] frozen when entry i+1 is locked TOR (ERRATA-0013)
//   B06 pmpcfg R=0/W=1 never stored (ERRATA-0014) B07 pmpcfg[6:5] == 0 (ERRATA-0015)
//   B08 entries >= PMP_ENTRIES read as zero on the PMP outputs
`include "def.vh"

module fv_csr #(
    parameter PMP_ENTRIES = 8
) (
    input wire        clk,
    input wire [11:0] csr_raddr,
    input wire        csr_we,
    input wire [11:0] csr_waddr,
    input wire [ 1:0] csr_op,
    input wire [31:0] csr_wdata,
    input wire [31:0] csr_old_val,
    input wire        instr_retired,
    input wire        trap_enter,
    input wire [31:0] trap_pc,
    input wire [31:0] trap_cause,
    input wire [31:0] trap_mtval,
    input wire        trap_exit,
    input wire        debug_csr_we,
    input wire [11:0] debug_csr_waddr,
    input wire [31:0] debug_csr_wdata,
    input wire        debug_halt_enter,
    input wire [31:0] debug_halt_pc,
    input wire [ 2:0] debug_halt_cause,
    input wire [31:0] trigger_csr_rdata,
    input wire [31:0] trigger_debug_csr_rdata,
    input wire        irq_external_pulse,
    input wire        mtip,
    input wire        msip,
    input wire        meip,
    // v2.0 csr inputs, free like the others
    input wire        wfi_sleep_i,
    input wire        nmi_i,
    input wire        instr_unretire
);
    reg init = 1'b1;
    always @(posedge clk) init <= 1'b0;
    wire resetn = !init;

    wire [31:0] csr_rdata, debug_csr_rdata, dpc_o, mtvec_o, mepc_o, irq_cause;
    wire        dcsr_step_o, dcsr_stepie_o, dcsr_ebreakm_o, irq_pending, irq_wake_pending;
    wire        trigger_csr_we, trigger_debug_csr_we;
    wire [11:0] trigger_csr_waddr, trigger_debug_csr_waddr;
    wire [31:0] trigger_csr_wdata, trigger_debug_csr_wdata;
    wire [32*8-1:0] pmp_addr_o;
    wire [ 8*8-1:0] pmp_cfg_o;

    csr #(.RV32A(0), .PMP_ENTRIES(PMP_ENTRIES)) u_csr (
        .clk(clk), .resetn(resetn), .wfi_sleep_i(wfi_sleep_i), .nmi_i(nmi_i),
        .csr_raddr(csr_raddr), .csr_rdata(csr_rdata),
        .csr_we(csr_we), .csr_waddr(csr_waddr), .csr_op(csr_op),
        .csr_wdata(csr_wdata), .csr_old_val(csr_old_val),
        .instr_retired(instr_retired), .instr_unretire(instr_unretire),
        .trap_enter(trap_enter), .trap_pc(trap_pc), .trap_cause(trap_cause), .trap_mtval(trap_mtval),
        .trap_exit(trap_exit),
        .debug_csr_we(debug_csr_we), .debug_csr_waddr(debug_csr_waddr),
        .debug_csr_wdata(debug_csr_wdata), .debug_csr_rdata(debug_csr_rdata),
        .debug_halt_enter(debug_halt_enter), .debug_halt_pc(debug_halt_pc),
        .debug_halt_cause(debug_halt_cause),
        .dpc_o(dpc_o), .dcsr_step_o(dcsr_step_o), .dcsr_stepie_o(dcsr_stepie_o), .dcsr_ebreakm_o(dcsr_ebreakm_o),
        .trigger_csr_rdata(trigger_csr_rdata), .trigger_debug_csr_rdata(trigger_debug_csr_rdata),
        .trigger_csr_we(trigger_csr_we), .trigger_csr_waddr(trigger_csr_waddr),
        .trigger_csr_wdata(trigger_csr_wdata),
        .trigger_debug_csr_we(trigger_debug_csr_we), .trigger_debug_csr_waddr(trigger_debug_csr_waddr),
        .trigger_debug_csr_wdata(trigger_debug_csr_wdata),
        .irq_external_pulse(irq_external_pulse), .mtip(mtip), .msip(msip), .meip(meip),
        .mtvec_o(mtvec_o), .mepc_o(mepc_o), .irq_pending(irq_pending), .irq_wake_pending(irq_wake_pending), .irq_cause(irq_cause),
        .pmp_addr_o(pmp_addr_o), .pmp_cfg_o(pmp_cfg_o)
    );

    // Core contract (core.v): trap_enter / trap_exit are single WB events, never together.
    always @* assume (!(trap_enter && trap_exit));
    // PCs handed to the CSR file are halfword aligned (IALIGN=16 with RVC).
    always @* assume (!trap_pc[0]);

    reg past_ok = 1'b0;
    always @(posedge clk) past_ok <= resetn;
    reg [7:0]  p_cfg  [0:7];
    reg [31:0] p_addr [0:7];
    integer k;
    always @(posedge clk) for (k = 0; k < 8; k = k + 1) begin
        p_cfg[k]  <= u_csr.pmpcfg_r[k];
        p_addr[k] <= u_csr.pmpaddr_r[k];
    end

    always @* if (resetn) begin
        B01_mtvec_direct_mode: assert (mtvec_o[1:0] == 2'b00);
        B02_epc_alignment:     assert (!mepc_o[0] && !dpc_o[0]);
        B03_mpp_misa_const:    assert (u_csr.mstatus_val[12:11] == 2'b11 && u_csr.misa_val == 32'h4000_1106);
    end

    genvar g;
    generate for (g = 0; g < 8; g = g + 1) begin : g_pmp
        if (g < PMP_ENTRIES) begin : g_on
            always @(posedge clk) if (resetn && past_ok && p_cfg[g][7])
                B04_pmp_lock_entry: assert (u_csr.pmpcfg_r[g] == p_cfg[g] && u_csr.pmpaddr_r[g] == p_addr[g]);
`ifndef NO_B05
            if (g + 1 < PMP_ENTRIES) begin : g_tor
                always @(posedge clk) if (resetn && past_ok && p_cfg[g+1][7] && p_cfg[g+1][4:3] == 2'b01)
                    B05_pmp_lock_tor_base: assert (u_csr.pmpaddr_r[g] == p_addr[g]);
            end
`endif
            always @* if (resetn) begin
                `ifndef NO_B06
                B06_pmp_no_w_without_r:    assert (!(u_csr.pmpcfg_r[g][1] && !u_csr.pmpcfg_r[g][0]));
`endif
                `ifndef NO_B07
                B07_pmp_cfg_reserved_zero: assert (u_csr.pmpcfg_r[g][6:5] == 2'b00);
`endif
            end
        end else begin : g_off
            always @* B08_pmp_unused_entries_zero: assert (pmp_cfg_o[g*8 +: 8] == 8'h0 &&
                                                           pmp_addr_o[g*32 +: 32] == 32'h0);
        end
    end endgenerate
endmodule
