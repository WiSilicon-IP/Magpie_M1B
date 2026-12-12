// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// cpu_m1b_axil_top.v — Magpie_M1 CPU with AXI4-Lite master interfaces
// -----------------------------------------------------------------------------
// Wraps cpu_m1b_top + axil_bridge to present standard AXI4-Lite masters
// (M1B P2.0: ibus_pipe2legacy / dbus_pipe2legacy turn the core's req / gnt /
// in-order-response buses into the bridge's held request, one access in flight):
//   M_AXI_I : instruction fetch (read-only)
//   M_AXI_D : data load/store   (read + write)
// Drop-in for AXI-based SoC interconnect. Behaviour is bit-identical to the
// native cpu_m1b_top across any AXI4-Lite slave that returns the same data
// (verified by lockstep against the native wrapper). See integration guide.
// =============================================================================
`default_nettype none

module cpu_m1b_axil_top #(
    parameter [31:0] RESET_PC = 32'h0000_0000,
    parameter RV32A = 0,
    parameter PMP_ENTRIES = 0,
    parameter PMP_GRANULARITY = 0,
    parameter [31:0] MIMPID = 32'h0002_0000,   // M1B P2.0
    parameter integer BTB_ENTRIES = 16
)(
    input  wire        clk,
    input  wire        resetn,
    input  wire [31:0] reset_pc,

    output wire        trap,
    output wire        core_wfi,
    input  wire        irq_external_pulse,

    // ---- M_AXI_I : AXI4-Lite read-only (instruction) ----
    output wire        m_axi_i_arvalid,
    input  wire        m_axi_i_arready,
    output wire [31:0] m_axi_i_araddr,
    output wire [ 2:0] m_axi_i_arprot,
    input  wire        m_axi_i_rvalid,
    output wire        m_axi_i_rready,
    input  wire [31:0] m_axi_i_rdata,
    input  wire [ 1:0] m_axi_i_rresp,

    // ---- M_AXI_D : AXI4-Lite read+write (data) ----
    output wire        m_axi_d_arvalid,
    input  wire        m_axi_d_arready,
    output wire [31:0] m_axi_d_araddr,
    output wire [ 2:0] m_axi_d_arprot,
    input  wire        m_axi_d_rvalid,
    output wire        m_axi_d_rready,
    input  wire [31:0] m_axi_d_rdata,
    input  wire [ 1:0] m_axi_d_rresp,
    output wire        m_axi_d_awvalid,
    input  wire        m_axi_d_awready,
    output wire [31:0] m_axi_d_awaddr,
    output wire [ 2:0] m_axi_d_awprot,
    output wire        m_axi_d_wvalid,
    input  wire        m_axi_d_wready,
    output wire [31:0] m_axi_d_wdata,
    output wire [ 3:0] m_axi_d_wstrb,
    input  wire        m_axi_d_bvalid,
    output wire        m_axi_d_bready,
    input  wire [ 1:0] m_axi_d_bresp,

    output wire        dbg_axi_err,
    output wire [31:0] dbg_pc,
    output wire [31:0] dbg_instr,
    output wire [ 2:0] dbg_state
);
    // core pins (req / gnt / in-order response)
    wire        p_ibus_req, p_ibus_gnt, p_ibus_ready, p_ibus_err;
    wire [31:0] p_ibus_addr, p_ibus_rdata;
    wire        p_dbus_req, p_dbus_we, p_dbus_gnt, p_dbus_ready, p_dbus_err;
    wire [31:0] p_dbus_addr, p_dbus_wdata, p_dbus_rdata;
    wire [ 3:0] p_dbus_wstrb;
    // held-request bus between the adapters and the bridge
    wire        ibus_req, ibus_ready, ibus_err;
    wire [31:0] ibus_addr, ibus_rdata;
    wire        dbus_req, dbus_we, dbus_ready, dbus_err;
    wire [31:0] dbus_addr, dbus_wdata, dbus_rdata;
    wire [ 3:0] dbus_wstrb;
    wire        bp_taken_unused, bp_slot_unused, bp_len32_unused;
    wire [31:0] bp_target_unused;
    wire        dbg_dummy_halted;
    wire        dbg_dummy_mode;
    wire [31:0] dbg_dummy_acc_rdata;
    wire        dbg_dummy_acc_err;

    cpu_m1b_top #(
        .RESET_PC(RESET_PC),
        .RV32A(RV32A),
        .PMP_ENTRIES(PMP_ENTRIES),
        .PMP_GRANULARITY(PMP_GRANULARITY),
        .MIMPID(MIMPID),
        .BTB_ENTRIES(BTB_ENTRIES)
    ) u_cpu (
        .clk(clk), .resetn(resetn), .reset_pc(reset_pc), .trap(trap), .core_wfi(core_wfi),
        .ibus_req(p_ibus_req), .ibus_addr(p_ibus_addr), .ibus_gnt(p_ibus_gnt),
        .ibus_ready(p_ibus_ready), .ibus_rdata(p_ibus_rdata), .ibus_err(p_ibus_err),
        .dbus_req(p_dbus_req), .dbus_addr(p_dbus_addr), .dbus_we(p_dbus_we),
        .dbus_wstrb(p_dbus_wstrb), .dbus_wdata(p_dbus_wdata), .dbus_gnt(p_dbus_gnt),
        .dbus_ready(p_dbus_ready), .dbus_rdata(p_dbus_rdata), .dbus_err(p_dbus_err),
        .irq_external_pulse(irq_external_pulse), .nmi_i(1'b0),
        .mtip(1'b0), .msip(1'b0),
        .meip               (1'b0),
        .dm_halt_req        (1'b0),
        .dm_resume_req      (1'b0),
        .dm_hart_halted     (dbg_dummy_halted),
        .debug_mode         (dbg_dummy_mode),
        .dm_acc_en          (1'b0),
        .dm_acc_write       (1'b0),
        .dm_acc_regno       (16'h0),
        .dm_acc_wdata       (32'h0),
        .dm_acc_rdata       (dbg_dummy_acc_rdata),
        .dm_acc_err         (dbg_dummy_acc_err),
        .dbg_pc(dbg_pc), .dbg_instr(dbg_instr), .dbg_state(dbg_state),
        .bp_pred_taken_o(bp_taken_unused), .bp_pred_target_o(bp_target_unused),
        .bp_pred_slot_o(bp_slot_unused), .bp_pred_len32_o(bp_len32_unused),
        .bp_ext_taken_i(1'b0), .bp_ext_target_i(32'h0), .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0)
    );

    ibus_pipe2legacy u_iadapt (
        .clk(clk), .rst_n(resetn),
        .m_req(p_ibus_req), .m_addr(p_ibus_addr), .m_gnt(p_ibus_gnt),
        .m_rvalid(p_ibus_ready), .m_rdata(p_ibus_rdata), .m_err(p_ibus_err),
        .s_req(ibus_req), .s_addr(ibus_addr), .s_ready(ibus_ready), .s_rdata(ibus_rdata), .s_err(ibus_err));
    dbus_pipe2legacy u_dadapt (
        .clk(clk), .rst_n(resetn),
        .m_req(p_dbus_req), .m_addr(p_dbus_addr), .m_we(p_dbus_we), .m_be(p_dbus_wstrb),
        .m_wdata(p_dbus_wdata), .m_gnt(p_dbus_gnt),
        .m_rvalid(p_dbus_ready), .m_rdata(p_dbus_rdata), .m_err(p_dbus_err),
        .s_req(dbus_req), .s_addr(dbus_addr), .s_we(dbus_we), .s_wstrb(dbus_wstrb), .s_wdata(dbus_wdata),
        .s_ready(dbus_ready), .s_rdata(dbus_rdata), .s_err(dbus_err));

    axil_bridge u_axil (
        .clk(clk), .resetn(resetn),
        .ibus_req(ibus_req), .ibus_addr(ibus_addr),
        .ibus_ready(ibus_ready), .ibus_rdata(ibus_rdata),
        .dbus_req(dbus_req), .dbus_addr(dbus_addr), .dbus_we(dbus_we),
        .dbus_wstrb(dbus_wstrb), .dbus_wdata(dbus_wdata),
        .dbus_ready(dbus_ready), .dbus_rdata(dbus_rdata),
        .m_axi_i_arvalid(m_axi_i_arvalid), .m_axi_i_arready(m_axi_i_arready),
        .m_axi_i_araddr(m_axi_i_araddr), .m_axi_i_arprot(m_axi_i_arprot),
        .m_axi_i_rvalid(m_axi_i_rvalid), .m_axi_i_rready(m_axi_i_rready),
        .m_axi_i_rdata(m_axi_i_rdata), .m_axi_i_rresp(m_axi_i_rresp),
        .m_axi_d_arvalid(m_axi_d_arvalid), .m_axi_d_arready(m_axi_d_arready),
        .m_axi_d_araddr(m_axi_d_araddr), .m_axi_d_arprot(m_axi_d_arprot),
        .m_axi_d_rvalid(m_axi_d_rvalid), .m_axi_d_rready(m_axi_d_rready),
        .m_axi_d_rdata(m_axi_d_rdata), .m_axi_d_rresp(m_axi_d_rresp),
        .m_axi_d_awvalid(m_axi_d_awvalid), .m_axi_d_awready(m_axi_d_awready),
        .m_axi_d_awaddr(m_axi_d_awaddr), .m_axi_d_awprot(m_axi_d_awprot),
        .m_axi_d_wvalid(m_axi_d_wvalid), .m_axi_d_wready(m_axi_d_wready),
        .m_axi_d_wdata(m_axi_d_wdata), .m_axi_d_wstrb(m_axi_d_wstrb),
        .m_axi_d_bvalid(m_axi_d_bvalid), .m_axi_d_bready(m_axi_d_bready),
        .m_axi_d_bresp(m_axi_d_bresp),
        .dbg_axi_err(dbg_axi_err), .ibus_err(ibus_err), .dbus_err(dbus_err)
    );
endmodule
`default_nettype wire
