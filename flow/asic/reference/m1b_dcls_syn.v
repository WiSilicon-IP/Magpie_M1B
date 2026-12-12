// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Synthesis-only wrapper for PPA: main cpu_m1b_top + cpu_m1b_lockstep (shadow core, delay lines, comparator)
// with the cpu_m1b_top pins, as magpie_m1b_soc_top g_lockstep connects them. The shadow clock is the main clock
// (no clock gate cell), so one clock constrains both cores. Not part of any simulation filelist.
`default_nettype none
module m1b_dcls_syn #(
    parameter        RV32A           = 1,
    parameter        PMP_ENTRIES     = 8,
    parameter        NMI_EN          = 1,
    parameter        BUS_ERR_EN      = 1,
    parameter integer OFFSET         = 2,
    parameter        SHADOW_BP       = 0
) (
    input  wire        clk,
    input  wire        resetn,
    input  wire [31:0] reset_pc,
    output wire        trap,
    output wire        core_wfi,
    output wire        ibus_req,
    output wire [31:0] ibus_addr,
    input  wire        ibus_gnt,
    input  wire        ibus_ready,
    input  wire [31:0] ibus_rdata,
    input  wire        ibus_err,
    output wire        dbus_req,
    output wire [31:0] dbus_addr,
    output wire        dbus_we,
    output wire [ 3:0] dbus_wstrb,
    output wire [31:0] dbus_wdata,
    input  wire        dbus_gnt,
    input  wire        dbus_ready,
    input  wire [31:0] dbus_rdata,
    input  wire        dbus_err,
    input  wire        irq_external_pulse,
    input  wire        mtip,
    input  wire        msip,
    input  wire        meip,
    input  wire        nmi_i,
    input  wire        dm_halt_req,
    input  wire        dm_resume_req,
    output wire        dm_hart_halted,
    output wire        debug_mode,
    input  wire        dm_acc_en,
    input  wire        dm_acc_write,
    input  wire [15:0] dm_acc_regno,
    input  wire [31:0] dm_acc_wdata,
    output wire [31:0] dm_acc_rdata,
    output wire        dm_acc_err,
    output wire [31:0] dbg_pc,
    output wire [31:0] dbg_instr,
    output wire [ 2:0] dbg_state,
    input  wire        main_clk_en,
    input  wire        test_mode,
    input  wire        selftest,
    input  wire        err_clr,
    output wire        cmp_en,
    output wire [ 1:0] err,
    output wire        err_pulse,
    output wire        shadow_clk_en
);
    wire        bp_taken, bp_slot, bp_len32;
    wire [31:0] bp_target;
    cpu_m1b_top #(.RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES), .NMI_EN(NMI_EN), .BUS_ERR_EN(BUS_ERR_EN)) u_main (
        .clk(clk), .resetn(resetn), .reset_pc(reset_pc), .trap(trap), .core_wfi(core_wfi),
        .ibus_req(ibus_req), .ibus_addr(ibus_addr), .ibus_gnt(ibus_gnt), .ibus_ready(ibus_ready),
        .ibus_rdata(ibus_rdata), .ibus_err(ibus_err),
        .dbus_req(dbus_req), .dbus_addr(dbus_addr), .dbus_we(dbus_we), .dbus_wstrb(dbus_wstrb),
        .dbus_wdata(dbus_wdata), .dbus_gnt(dbus_gnt), .dbus_ready(dbus_ready), .dbus_rdata(dbus_rdata),
        .dbus_err(dbus_err),
        .irq_external_pulse(irq_external_pulse), .mtip(mtip), .msip(msip), .meip(meip), .nmi_i(nmi_i),
        .dm_halt_req(dm_halt_req), .dm_resume_req(dm_resume_req), .dm_hart_halted(dm_hart_halted),
        .debug_mode(debug_mode), .dm_acc_en(dm_acc_en), .dm_acc_write(dm_acc_write),
        .dm_acc_regno(dm_acc_regno), .dm_acc_wdata(dm_acc_wdata), .dm_acc_rdata(dm_acc_rdata),
        .dm_acc_err(dm_acc_err), .dbg_pc(dbg_pc), .dbg_instr(dbg_instr), .dbg_state(dbg_state),
        .bp_pred_taken_o(bp_taken), .bp_pred_target_o(bp_target), .bp_pred_slot_o(bp_slot),
        .bp_pred_len32_o(bp_len32),
        .bp_ext_taken_i(1'b0), .bp_ext_target_i(32'h0), .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0)
    );
    cpu_m1b_lockstep #(.RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES), .NMI_EN(NMI_EN), .BUS_ERR_EN(BUS_ERR_EN),
                    .OFFSET(OFFSET), .SHADOW_BP(SHADOW_BP)) u_lockstep (
        .clk_i(clk), .shadow_clk_i(clk), .shadow_clk_en_o(shadow_clk_en),
        .resetn_i(resetn), .reset_pc_i(reset_pc), .main_clk_en_i(main_clk_en),
        .ibus_gnt_i(ibus_gnt), .ibus_ready_i(ibus_ready), .ibus_rdata_i(ibus_rdata), .ibus_err_i(ibus_err),
        .dbus_gnt_i(dbus_gnt), .dbus_ready_i(dbus_ready), .dbus_rdata_i(dbus_rdata), .dbus_err_i(dbus_err),
        .irq_external_pulse_i(irq_external_pulse), .mtip_i(mtip), .msip_i(msip), .meip_i(meip), .nmi_i(nmi_i),
        .dm_halt_req_i(dm_halt_req), .dm_resume_req_i(dm_resume_req),
        .dm_acc_en_i(dm_acc_en), .dm_acc_write_i(dm_acc_write),
        .dm_acc_regno_i(dm_acc_regno), .dm_acc_wdata_i(dm_acc_wdata),
        .bp_pred_taken_i(bp_taken), .bp_pred_target_i(bp_target), .bp_pred_slot_i(bp_slot),
        .bp_pred_len32_i(bp_len32),
        .trap_i(trap), .core_wfi_i(core_wfi), .ibus_req_i(ibus_req), .ibus_addr_i(ibus_addr),
        .dbus_req_i(dbus_req), .dbus_addr_i(dbus_addr), .dbus_we_i(dbus_we), .dbus_wstrb_i(dbus_wstrb),
        .dbus_wdata_i(dbus_wdata), .dm_hart_halted_i(dm_hart_halted), .debug_mode_i(debug_mode),
        .dm_acc_rdata_i(dm_acc_rdata), .dm_acc_err_i(dm_acc_err),
        .dbg_pc_i(dbg_pc), .dbg_instr_i(dbg_instr), .dbg_state_i(dbg_state),
        .test_mode_i(test_mode), .selftest_i(selftest), .err_clr_i(err_clr),
        .cmp_en_o(cmp_en), .err_o(err), .err_pulse_o(err_pulse)
    );
endmodule
`default_nettype wire
