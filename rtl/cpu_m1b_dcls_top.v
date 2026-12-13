// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// cpu_m1b_dcls_top — Magpie M1B P2.0 CPU with optional dual-core lockstep (DCLS)
//
//   LOCKSTEP = 0 : the single core. Only cpu_m1b_top (u_main) is built;
//                  the lockstep pins are tied to their idle values.
//   LOCKSTEP = 1 : u_main + cpu_m1b_lockstep (shadow core, delay lines, comparator).
//
// Buses: req / gnt / in-order response on both ports (see cpu_m1b_top). The
// checker authorizes data requests, so bus adapters stay outside the sphere.
//
// Clocks: clk is the main core clock (may be gated by the integrator for WFI),
// clk_free is the ungated clock, shadow_clk is clk_free gated with shadow_clk_en
// by the integrator's clock-gate cell (no technology cell is instantiated here).
// When the main clock is never gated, tie clk_en = 1 and shadow_clk = clk_free.
// =============================================================================

`include "def.vh"

module cpu_m1b_dcls_top #(
    parameter [31:0] RESET_PC        = 32'h0000_0000,
    parameter        RV32A           = 0,
    parameter        PMP_ENTRIES     = 0,
    parameter        PMP_GRANULARITY = 0,
    parameter [31:0] MIMPID          = 32'h0002_0000,   // M1B P2.0
    parameter integer BTB_ENTRIES    = 16,
    parameter        LOCKSTEP        = 0,
    parameter integer LOCKSTEP_OFFSET = 2,              // 1..3 cycles
    parameter        SHADOW_BP       = 0,               // 1 = shadow keeps its own BTB
    parameter        NMI_EN          = 0,
    parameter [31:0] NMI_CAUSE       = 32'h8000_0010,
    parameter        BUS_ERR_EN      = 0,
    parameter integer ISSUE_WIDTH=1, FETCH64=0, RF_LATCH=0, IBUF_LATCH=0,
    parameter integer Y_CARRY_SELECT=0, PIPELINED_BTB=0, MUL_FAST_WB=0, IBUF_SPARSE=0,
    parameter integer DBG_PARALLEL=0, INSTRET_FAST=0, TRIGGER_EARLY=0, STALL_PARALLEL=0
)(
    input             clk,
    input             resetn,
    input      [31:0] reset_pc,

    output            trap,
    output            core_wfi,

    output            ibus_req,
    output     [31:0] ibus_addr,
    input             ibus_gnt,
    input             ibus_ready,
    input [32*(1+FETCH64)-1:0] ibus_rdata,

    output            dbus_req,
    output     [31:0] dbus_addr,
    output            dbus_we,
    output     [ 3:0] dbus_wstrb,
    output     [31:0] dbus_wdata,
    input             dbus_gnt,
    input             dbus_ready,
    input      [31:0] dbus_rdata,

    input             irq_external_pulse,
    input             mtip,
    input             msip,
    input             meip,
    input             nmi_i,               // used only when NMI_EN = 1
    input [FETCH64:0] ibus_err,            // used only when BUS_ERR_EN = 1
    input             dbus_err,

    input             dm_halt_req,
    input             dm_resume_req,
    output            dm_hart_halted,
    output            debug_mode,
    input             dm_acc_en,
    input             dm_acc_write,
    input      [15:0] dm_acc_regno,
    input      [31:0] dm_acc_wdata,
    output     [31:0] dm_acc_rdata,
    output            dm_acc_err,

    output     [31:0] dbg_pc,
    output     [31:0] dbg_instr,
    output     [ 2:0] dbg_state,

    // ---- lockstep (ignored / idle when LOCKSTEP = 0) ----
    input             clk_free,
    input             clk_en,
    input             shadow_clk,
    output            shadow_clk_en,
    input             test_mode_i,
    input             lockstep_selftest_i,
    input             lockstep_err_clr_i,
    output            lockstep_cmp_en_o,
    output     [ 1:0] lockstep_err_o,       // 2'b01 = no error
    output            lockstep_err_pulse_o
);

    wire        bp_pred_taken;
    wire [31:0] bp_pred_target;
    wire        bp_pred_slot, bp_pred_len32;

    wire [300:0] retire;
    wire raw_req, raw_we, raw_gnt;
    wire [31:0] raw_addr, raw_wdata;
    wire [3:0] raw_wstrb;
    cpu_m1b_top #(
        .ISSUE_WIDTH(ISSUE_WIDTH), .FETCH64(FETCH64), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
        .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
        .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE), .DBG_PARALLEL(DBG_PARALLEL),
        .INSTRET_FAST(INSTRET_FAST), .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
        .RESET_PC(RESET_PC), .RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES),
        .PMP_GRANULARITY(PMP_GRANULARITY), .MIMPID(MIMPID), .BTB_ENTRIES(BTB_ENTRIES), .BP_EXTERNAL(0),
        .NMI_EN(NMI_EN), .NMI_CAUSE(NMI_CAUSE), .BUS_ERR_EN(BUS_ERR_EN)
    ) u_main (
        .clk(clk), .resetn(resetn), .reset_pc(reset_pc),
        .trap(trap), .core_wfi(core_wfi),
        .ibus_req(ibus_req), .ibus_addr(ibus_addr), .ibus_gnt(ibus_gnt), .ibus_ready(ibus_ready),
        .ibus_rdata(ibus_rdata), .ibus_err(ibus_err),
        .retire_o(retire), .dbus_req(raw_req), .dbus_addr(raw_addr), .dbus_we(raw_we), .dbus_wstrb(raw_wstrb),
        .dbus_wdata(raw_wdata), .dbus_gnt(raw_gnt), .dbus_ready(dbus_ready), .dbus_rdata(dbus_rdata),
        .dbus_err(dbus_err),
        .irq_external_pulse(irq_external_pulse), .mtip(mtip), .msip(msip), .meip(meip), .nmi_i(nmi_i),
        .dm_halt_req(dm_halt_req), .dm_resume_req(dm_resume_req),
        .dm_hart_halted(dm_hart_halted), .debug_mode(debug_mode),
        .dm_acc_en(dm_acc_en), .dm_acc_write(dm_acc_write), .dm_acc_regno(dm_acc_regno),
        .dm_acc_wdata(dm_acc_wdata), .dm_acc_rdata(dm_acc_rdata), .dm_acc_err(dm_acc_err),
        .dbg_pc(dbg_pc), .dbg_instr(dbg_instr), .dbg_state(dbg_state),
        .bp_pred_taken_o(bp_pred_taken), .bp_pred_target_o(bp_pred_target),
        .bp_pred_slot_o(bp_pred_slot), .bp_pred_len32_o(bp_pred_len32),
        .bp_ext_taken_i(1'b0), .bp_ext_target_i(32'h0), .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0)
    );

    generate
    if (LOCKSTEP != 0) begin : g_lockstep
        cpu_m1b_lockstep #(
            .ISSUE_WIDTH(ISSUE_WIDTH), .FETCH64(FETCH64), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
            .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
            .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE), .DBG_PARALLEL(DBG_PARALLEL),
            .INSTRET_FAST(INSTRET_FAST), .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
            .RESET_PC(RESET_PC), .RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES),
            .PMP_GRANULARITY(PMP_GRANULARITY), .MIMPID(MIMPID), .BTB_ENTRIES(BTB_ENTRIES),
            .OFFSET(LOCKSTEP_OFFSET), .SHADOW_BP(SHADOW_BP), .NMI_EN(NMI_EN), .NMI_CAUSE(NMI_CAUSE),
            .BUS_ERR_EN(BUS_ERR_EN)
        ) u_lockstep (
            .clk_i(clk_free), .shadow_clk_i(shadow_clk), .shadow_clk_en_o(shadow_clk_en),
            .resetn_i(resetn), .reset_pc_i(reset_pc), .main_clk_en_i(clk_en),
            .ibus_gnt_i(ibus_gnt), .ibus_ready_i(ibus_ready), .ibus_rdata_i(ibus_rdata),
            .ibus_err_i((BUS_ERR_EN != 0) ? ibus_err : '0),
            .dbus_gnt_i(raw_gnt), .dbus_ready_i(dbus_ready), .dbus_rdata_i(dbus_rdata),
            .dbus_err_i((BUS_ERR_EN != 0) ? dbus_err : 1'b0),
            .irq_external_pulse_i(irq_external_pulse), .mtip_i(mtip), .msip_i(msip), .meip_i(meip),
            .nmi_i((NMI_EN != 0) ? nmi_i : 1'b0),
            .dm_halt_req_i(dm_halt_req), .dm_resume_req_i(dm_resume_req),
            .dm_acc_en_i(dm_acc_en), .dm_acc_write_i(dm_acc_write),
            .dm_acc_regno_i(dm_acc_regno), .dm_acc_wdata_i(dm_acc_wdata),
            .bp_pred_taken_i(bp_pred_taken), .bp_pred_target_i(bp_pred_target),
            .bp_pred_slot_i(bp_pred_slot), .bp_pred_len32_i(bp_pred_len32),
            .trap_i(trap), .core_wfi_i(core_wfi),
            .ibus_req_i(ibus_req), .ibus_addr_i(ibus_addr),
            .retire_i(retire), .bus_gnt_i(dbus_gnt), .cpu_gnt_o(raw_gnt),
            .bus_req_o(dbus_req), .bus_addr_o(dbus_addr), .bus_we_o(dbus_we),
            .bus_wstrb_o(dbus_wstrb), .bus_wdata_o(dbus_wdata),
            .dbus_req_i(raw_req), .dbus_addr_i(raw_addr), .dbus_we_i(raw_we),
            .dbus_wstrb_i(raw_wstrb), .dbus_wdata_i(raw_wdata),
            .dm_hart_halted_i(dm_hart_halted), .debug_mode_i(debug_mode),
            .dm_acc_rdata_i(dm_acc_rdata), .dm_acc_err_i(dm_acc_err),
            .dbg_pc_i(dbg_pc), .dbg_instr_i(dbg_instr), .dbg_state_i(dbg_state),
            .test_mode_i(test_mode_i), .selftest_i(lockstep_selftest_i), .err_clr_i(lockstep_err_clr_i),
            .cmp_en_o(lockstep_cmp_en_o), .err_o(lockstep_err_o), .err_pulse_o(lockstep_err_pulse_o)
        );
    end else begin : g_single
        assign dbus_req = raw_req;
        assign dbus_addr = raw_addr;
        assign dbus_we = raw_we;
        assign dbus_wstrb = raw_wstrb;
        assign dbus_wdata = raw_wdata;
        assign raw_gnt = dbus_gnt;
        assign shadow_clk_en        = 1'b0;
        assign lockstep_cmp_en_o    = 1'b0;
        assign lockstep_err_o       = 2'b01;
        assign lockstep_err_pulse_o = 1'b0;
    end
    endgenerate

endmodule
