// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// cpu_m1b_top.v — M1B P2.0 CPU top for the Magpie SoC
// -----------------------------------------------------------------------------
// SoC-facing ports keep the cpu_m1b_top names. Both buses are pipelined (OBI style):
//   *_req / addr (/ we / wstrb / wdata) presented, *_gnt = accepted, *_ready = in-order
//   response one or more cycles after the grant (reads and writes), *_rdata / *_err with it.
// The SoC connects them straight to the fast path in pipelined mode, or through
// ibus_pipe2legacy / dbus_pipe2legacy where the slave keeps the legacy held request.
//
// bp_pred_* export this core's fetch-address prediction; a lockstep shadow (cpu_m1b_lockstep,
// BP_EXTERNAL = 1) takes it, delayed, on bp_ext_*. Tie bp_ext_* to 0 otherwise.
// =============================================================================
`default_nettype none
module cpu_m1b_top #(
    parameter [31:0] RESET_PC        = 32'h0000_0000,
    parameter        RV32A           = 0,     // 1: LR / SC / AMO
    parameter        PMP_ENTRIES     = 0,     // 0 / 4 / 8
    parameter        PMP_GRANULARITY = 0,
    parameter        NMI_EN          = 0,     // 1: nmi_i is a non-maskable interrupt
    parameter [31:0] NMI_CAUSE       = 32'h8000_0010,
    parameter [31:0] MIMPID          = 32'h0002_0000,   // M1B P2.0
    parameter        BUS_ERR_EN      = 0,     // 1: bus errors are precise access faults
    parameter integer ISSUE_WIDTH = 1,
    parameter integer FETCH64 = 0,
    parameter integer BTB_ENTRIES    = 16,
    parameter        BP_EXTERNAL     = 0,      // 1: lockstep shadow (prediction from bp_ext_*)
    parameter integer BP_EXPORT_REG = 0, // Register prediction monitor outputs (FETCH64 only)
    parameter integer RF_LATCH = 0,
    parameter integer IBUF_LATCH = 0,
    parameter integer Y_CARRY_SELECT = 0,
    parameter integer PIPELINED_BTB = 0,
    parameter integer MUL_FAST_WB = 0,
    parameter integer IBUF_SPARSE = 0,
    parameter integer DBG_PARALLEL = 0,
    parameter integer INSTRET_FAST = 0,
    parameter integer TRIGGER_EARLY = 0,
    parameter integer STALL_PARALLEL = 0
) (
    input  wire        clk,
    input  wire        resetn,
    input  wire [31:0] reset_pc,              // reset vector (as cpu_m1b_top: the pin is used)
    output wire        trap,                  // sticky: a synchronous exception was taken
    output wire        core_wfi,
    // instruction bus (pipelined)
    output wire        ibus_req,
    output wire [31:0] ibus_addr,
    input  wire        ibus_gnt,
    input  wire        ibus_ready,
    input  wire [32*(1+FETCH64)-1:0] ibus_rdata,
    input  wire [FETCH64:0] ibus_err,
    // data bus (pipelined)
    output wire        dbus_req,
    output wire [31:0] dbus_addr,
    output wire        dbus_we,
    output wire [ 3:0] dbus_wstrb,
    output wire [31:0] dbus_wdata,
    input  wire        dbus_gnt,
    input  wire        dbus_ready,
    input  wire [31:0] dbus_rdata,
    input  wire        dbus_err,
    // interrupts
    input  wire        irq_external_pulse,
    input  wire        mtip,
    input  wire        msip,
    input  wire        meip,
    input  wire        nmi_i,
    // debug module interface (M1B P2.0 debug: halt / resume / step, abstract GPR / CSR access, triggers)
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
    // lockstep predictor export / import
    output wire        bp_pred_taken_o,
    output wire [31:0] bp_pred_target_o,
    output wire        bp_pred_slot_o,
    output wire        bp_pred_len32_o,
    input  wire        bp_ext_taken_i,
    input  wire [31:0] bp_ext_target_i,
    input  wire        bp_ext_slot_i,
    input  wire        bp_ext_len32_i,
    output wire [300:0] retire_o
);
    wire c1_valid;
    wire [31:0] c1_pc, c1_insn, c1_wdata, t_mtval;
    wire [4:0] c1_rd;
    wire        c_valid, t_valid, t_stop;
    wire [31:0] c_pc, c_insn, c_wdata, t_pc, t_cause;
    wire [ 4:0] c_rd;
    wire        d_we_w;
    wire [ 3:0] d_be_w;

    // The wide fetch core uses internal prediction. Only its observation
    // port may be delayed. Narrow lockstep replay stays cycle aligned.
    wire [34:0] prediction;
    generate if ((FETCH64 != 0) && (BP_EXPORT_REG != 0)) begin : g_bp_monitor
        reg [34:0] snapshot;
        always @(posedge clk)
            if (!resetn) snapshot <= 35'b0;
            else         snapshot <= prediction;
        assign {bp_pred_taken_o, bp_pred_target_o, bp_pred_slot_o, bp_pred_len32_o} = snapshot;
    end else begin : g_bp_direct
        assign {bp_pred_taken_o, bp_pred_target_o, bp_pred_slot_o, bp_pred_len32_o} = prediction;
    end endgenerate

    core #(.ISSUE_WIDTH(ISSUE_WIDTH), .FETCH64(FETCH64), .RESET_PC(RESET_PC), .BTB_ENTRIES(BTB_ENTRIES), .BUS_ERR_EN(BUS_ERR_EN),
              .PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY), .RV32A(RV32A),
              .DEBUG_EN(1), .NMI_EN(NMI_EN), .NMI_CAUSE(NMI_CAUSE), .USE_RESET_PC_PIN(1), .MIMPID(MIMPID),
              .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
              .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
              .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
              .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
              .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
              .BP_EXTERNAL(BP_EXTERNAL)) u_core (
        .clk(clk), .resetn(resetn),
        .i_req(ibus_req), .i_addr(ibus_addr), .i_gnt(ibus_gnt), .i_rvalid(ibus_ready), .i_rdata(ibus_rdata), .i_err(ibus_err),
        .d_req(dbus_req), .d_we(d_we_w), .d_be(d_be_w), .d_addr(dbus_addr), .d_wdata(dbus_wdata),
        .d_gnt(dbus_gnt), .d_rvalid(dbus_ready), .d_rdata(dbus_rdata), .d_err(dbus_err),
        .irq_external_pulse(irq_external_pulse), .mtip(mtip), .msip(msip), .meip(meip),
        .c1_valid(c1_valid), .c1_pc(c1_pc), .c1_insn(c1_insn), .c1_rd(c1_rd), .c1_wdata(c1_wdata), .t_mtval(t_mtval),
        .c_valid(c_valid), .c_pc(c_pc), .c_insn(c_insn), .c_rd(c_rd), .c_wdata(c_wdata),
        .t_valid(t_valid), .t_pc(t_pc), .t_cause(t_cause), .t_stop(t_stop), .core_wfi(core_wfi),
        .dm_halt_req(dm_halt_req), .dm_resume_req(dm_resume_req), .dm_hart_halted(dm_hart_halted),
        .dm_acc_en(dm_acc_en), .dm_acc_write(dm_acc_write), .dm_acc_regno(dm_acc_regno),
        .dm_acc_wdata(dm_acc_wdata), .dm_acc_rdata(dm_acc_rdata), .dm_acc_err(dm_acc_err),
        .nmi_i(nmi_i), .reset_pc(reset_pc), .dbg_state(dbg_state),
        .bp_pred_taken_o(prediction[34]), .bp_pred_target_o(prediction[33:2]),
        .bp_pred_slot_o(prediction[1]), .bp_pred_len32_o(prediction[0]),
        .bp_ext_taken_i(bp_ext_taken_i), .bp_ext_target_i(bp_ext_target_i),
        .bp_ext_slot_i(bp_ext_slot_i), .bp_ext_len32_i(bp_ext_len32_i)
    );
    // Two 102-bit retire records and a 97-bit trap record. Suppress idle data.
    assign retire_o = {
        c_valid,  c_valid  ? {c_pc, c_insn, c_rd, c_wdata} : 101'b0,
        c1_valid, c1_valid ? {c1_pc, c1_insn, c1_rd, c1_wdata} : 101'b0,
        t_valid,  t_valid  ? {t_pc, t_cause, t_mtval} : 96'b0
    };
    assign debug_mode = dm_hart_halted;
    assign dbus_we    = d_we_w;
    assign dbus_wstrb = d_we_w ? d_be_w : 4'h0;   // SoC dbus convention: a read has wstrb = 0

    reg trap_q;
    always @(posedge clk)   // synchronous reset, as core
        if (!resetn)                         trap_q <= 1'b0;
        else if (t_valid && !t_cause[31])    trap_q <= 1'b1;
    assign trap = trap_q;

    // last retired instruction (debug visibility, as cpu_m1b_top dbg_pc / dbg_instr)
    reg [31:0] dbg_pc_q, dbg_instr_q;
    always @(posedge clk)   // synchronous reset, as core
        if (!resetn) begin dbg_pc_q <= 32'h0; dbg_instr_q <= 32'h0; end
        else if (c1_valid) begin dbg_pc_q <= c1_pc; dbg_instr_q <= c1_insn; end
        else if (c_valid) begin dbg_pc_q <= c_pc; dbg_instr_q <= c_insn; end
    assign dbg_pc    = dbg_pc_q;
    assign dbg_instr = dbg_instr_q;

    wire _unused = t_stop | (|c_wdata) | (|c_rd) | (|t_pc);
endmodule
`default_nettype wire
