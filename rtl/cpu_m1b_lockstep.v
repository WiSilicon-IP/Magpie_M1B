// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// cpu_m1b_lockstep — dual-core lockstep checker for cpu_m1b_top (M1B P2.0)
//
// Same structure and timing model as cpu_m1b_lockstep (v1.x); only the observed pins
// differ (cpu_m1b_top has pipelined buses: req / gnt, then ready / rdata / err).
// It sits beside an unmodified main cpu_m1b_top and contains
//   * the shadow cpu_m1b_top (narrow mode shares predictions unless SHADOW_BP=1: the shadow takes the main core's
//     fetch-address prediction as a delayed input; every prediction is still verified at
//     execution by both cores, a wrong one costs only a redirect),
//   * the input delay line  (OFFSET cycles, stored inverted),
//   * the main-output delay line (OFFSET+1 cycles, stored inverted),
//   * the comparator and the dual-rail, sticky error flag.
//
// Timing model (free-running clk_i, t = clock edge index):
//   shadow input  at t      = main input  at t-OFFSET
//   shadow clock enable t   = main clock enable t-OFFSET   (WFI clock gating)
//   shadow reset: asserts together with the main reset, releases OFFSET later
//   compare at t: shadow outputs registered once  vs  main outputs of t-OFFSET-1
//
// Reset requirements: resetn_i low for at least OFFSET+4 clk_i cycles. The data delay
// lines have no reset on purpose, so the shadow sees the same in-reset input history.
// reset_pc_i must be static.
//
// The main core is not touched: the checker now interposes on the data request/grant (the SoC-side bus
// adapters are outside the sphere of replication; their core-facing signals are inputs here).
// =============================================================================
`default_nettype none
module cpu_m1b_lockstep #(
    parameter [31:0] RESET_PC        = 32'h0000_0000,
    parameter        RV32A           = 0,    // all feature parameters must match the main core
    parameter        PMP_ENTRIES     = 0,
    parameter        PMP_GRANULARITY = 0,
    parameter        NMI_EN          = 0,
    parameter [31:0] NMI_CAUSE       = 32'h8000_0010,
    parameter [31:0] MIMPID          = 32'h0002_0000,
    parameter        BUS_ERR_EN      = 0,
    parameter integer BTB_ENTRIES    = 16,
    parameter integer OFFSET         = 2,    // temporal diversity, 1..3 cycles
    parameter        SHADOW_BP       = 0,    // wide always uses independent prediction
    parameter integer ISSUE_WIDTH=1, FETCH64=0, RF_LATCH=0, IBUF_LATCH=0,
    parameter integer Y_CARRY_SELECT=0, PIPELINED_BTB=0, MUL_FAST_WB=0, IBUF_SPARSE=0,
    parameter integer DBG_PARALLEL=0, INSTRET_FAST=0, TRIGGER_EARLY=0, STALL_PARALLEL=0
)(
    input  wire        clk_i,          // free-running clock (delay lines, comparator)
    input  wire        shadow_clk_i,   // shadow-core clock = clk_i gated by shadow_clk_en_o
    output wire        shadow_clk_en_o,
    input  wire        resetn_i,       // same reset as the main core (sync, active low)
    input  wire [31:0] reset_pc_i,     // static
    input  wire        main_clk_en_i,  // enable of the main core's clock gate (1 if ungated)

    // ---- main core inputs (observed) ----
    input  wire        ibus_gnt_i,
    input  wire        ibus_ready_i,
    input  wire [32*(1+FETCH64)-1:0] ibus_rdata_i,
    input  wire [FETCH64:0] ibus_err_i,
    input  wire        dbus_gnt_i,
    input  wire        dbus_ready_i,
    input  wire [31:0] dbus_rdata_i,
    input  wire        dbus_err_i,
    input  wire        irq_external_pulse_i,
    input  wire        mtip_i,
    input  wire        msip_i,
    input  wire        meip_i,
    input  wire        nmi_i,
    input  wire        dm_halt_req_i,
    input  wire        dm_resume_req_i,
    input  wire        dm_acc_en_i,
    input  wire        dm_acc_write_i,
    input  wire [15:0] dm_acc_regno_i,
    input  wire [31:0] dm_acc_wdata_i,
    input  wire        bp_pred_taken_i,     // main core prediction (ignored if SHADOW_BP=1)
    input  wire [31:0] bp_pred_target_i,
    input  wire        bp_pred_slot_i,
    input  wire        bp_pred_len32_i,

    // ---- main core outputs (observed, compared) ----
    input  wire        trap_i,
    input  wire        core_wfi_i,
    input  wire        ibus_req_i,
    input  wire [31:0] ibus_addr_i,
    input  wire        dbus_req_i,
    input  wire [31:0] dbus_addr_i,
    input  wire        dbus_we_i,
    input  wire [ 3:0] dbus_wstrb_i,
    input  wire [31:0] dbus_wdata_i,
    input  wire        dm_hart_halted_i,
    input  wire        debug_mode_i,
    input  wire [31:0] dm_acc_rdata_i,
    input  wire        dm_acc_err_i,
    input  wire [31:0] dbg_pc_i,
    input  wire [31:0] dbg_instr_i,
    input  wire [ 2:0] dbg_state_i,

    input wire [300:0] retire_i,
    input wire bus_gnt_i,
    output wire cpu_gnt_o, bus_req_o,
    output wire [31:0] bus_addr_o, bus_wdata_o,
    output wire bus_we_o,
    output wire [3:0] bus_wstrb_o,

    // ---- control / status ----
    input  wire        test_mode_i,        // scan/test: comparison masked
    input  wire        selftest_i,         // 1-cycle pulse: flip one compared bit (rotating index)
    input  wire        err_clr_i,          // clear the sticky error (system reset also clears it)
    output wire        cmp_en_o,           // comparison active
    output wire [ 1:0] err_o,              // dual rail: 2'b01 = no error, anything else = error
    output wire        err_pulse_o         // raw mismatch, one cycle per mismatching cycle
);

    localparam integer IW = 163 + 33*FETCH64;   // input vector width
    localparam integer OW = 207 + 301;   // compared output vector width

    // synopsys translate_off
    initial if (OFFSET < 1 || OFFSET > 3) begin
        $display("cpu_m1b_lockstep: OFFSET must be 1..3 (got %0d)", OFFSET); $finish;
    end

    // synopsys translate_on
    // ------------------------------------------------------------------ inputs
    wire [IW-1:0] in_vec = {
        dbus_err_i, ibus_err_i,
        nmi_i,
        main_clk_en_i,
        bp_pred_taken_i, bp_pred_target_i, bp_pred_slot_i, bp_pred_len32_i,
        ibus_gnt_i, ibus_ready_i, ibus_rdata_i,
        dbus_gnt_i, dbus_ready_i, dbus_rdata_i,
        irq_external_pulse_i, mtip_i, msip_i, meip_i,
        dm_halt_req_i, dm_resume_req_i,
        dm_acc_en_i, dm_acc_write_i, dm_acc_regno_i, dm_acc_wdata_i
    };

    // Delay line, stored inverted (diversity against common stuck/coupling faults).
    reg [IW-1:0] in_dly_n [0:OFFSET-1];
    integer k;
    always @(posedge clk_i) begin
        in_dly_n[0] <= ~in_vec;
        for (k = 1; k < OFFSET; k = k + 1)
            in_dly_n[k] <= in_dly_n[k-1];
    end
    wire [IW-1:0] s_in = ~in_dly_n[OFFSET-1];

    wire [FETCH64:0] s_ibus_err;
    wire        s_dbus_err, s_nmi, s_clk_en, s_bp_taken, s_bp_slot, s_bp_len32;
    wire [31:0] s_bp_target;
    wire        s_ibus_gnt, s_ibus_ready, s_dbus_gnt, s_dbus_ready;
    wire [32*(1+FETCH64)-1:0] s_ibus_rdata;
    wire [31:0] s_dbus_rdata;
    wire [300:0] s_retire;
    wire        s_irq_ext, s_mtip, s_msip, s_meip;
    wire        s_halt_req, s_resume_req, s_acc_en, s_acc_write;
    wire [15:0] s_acc_regno;
    wire [31:0] s_acc_wdata;
    assign {s_dbus_err, s_ibus_err, s_nmi, s_clk_en, s_bp_taken, s_bp_target, s_bp_slot, s_bp_len32,
            s_ibus_gnt, s_ibus_ready, s_ibus_rdata, s_dbus_gnt, s_dbus_ready, s_dbus_rdata,
            s_irq_ext, s_mtip, s_msip, s_meip, s_halt_req, s_resume_req,
            s_acc_en, s_acc_write, s_acc_regno, s_acc_wdata} = s_in;

    // ------------------------------------------------------------------- reset
    // Asserts with the main reset, releases OFFSET cycles later.
    reg [OFFSET-1:0] rst_sr;
    always @(posedge clk_i) begin
        if (!resetn_i) rst_sr <= {OFFSET{1'b0}};
        else           rst_sr <= (rst_sr << 1) | {{(OFFSET-1){1'b0}},1'b1};
    end
    wire shadow_resetn = rst_sr[OFFSET-1] & resetn_i;

    // The shadow needs its clock while in reset (synchronous reset).
    assign shadow_clk_en_o = s_clk_en | ~shadow_resetn;

    // ------------------------------------------------------------- shadow core
    wire        s_trap, s_core_wfi, s_ibus_req, s_dbus_req, s_dbus_we;
    wire [31:0] s_ibus_addr, s_dbus_addr, s_dbus_wdata;
    wire [ 3:0] s_dbus_wstrb;
    wire        s_hart_halted, s_debug_mode, s_acc_err;
    wire [31:0] s_acc_rdata, s_dbg_pc, s_dbg_instr;
    wire [ 2:0] s_dbg_state;

    cpu_m1b_top #(
        .ISSUE_WIDTH(ISSUE_WIDTH), .FETCH64(FETCH64), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
        .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
        .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE), .DBG_PARALLEL(DBG_PARALLEL),
        .INSTRET_FAST(INSTRET_FAST), .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
        .RESET_PC(RESET_PC), .RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY),
        .NMI_EN(NMI_EN), .NMI_CAUSE(NMI_CAUSE), .MIMPID(MIMPID), .BUS_ERR_EN(BUS_ERR_EN),
        .BTB_ENTRIES(BTB_ENTRIES), .BP_EXTERNAL((SHADOW_BP != 0 || FETCH64 != 0) ? 0 : 1)
    ) u_shadow (
        .retire_o(s_retire), .clk(shadow_clk_i), .resetn(shadow_resetn), .reset_pc(reset_pc_i),
        .trap(s_trap), .core_wfi(s_core_wfi),
        .ibus_req(s_ibus_req), .ibus_addr(s_ibus_addr), .ibus_gnt(s_ibus_gnt),
        .ibus_ready(s_ibus_ready), .ibus_rdata(s_ibus_rdata), .ibus_err(s_ibus_err),
        .dbus_req(s_dbus_req), .dbus_addr(s_dbus_addr), .dbus_we(s_dbus_we),
        .dbus_wstrb(s_dbus_wstrb), .dbus_wdata(s_dbus_wdata), .dbus_gnt(s_dbus_gnt),
        .dbus_ready(s_dbus_ready), .dbus_rdata(s_dbus_rdata), .dbus_err(s_dbus_err),
        .irq_external_pulse(s_irq_ext), .mtip(s_mtip), .msip(s_msip), .meip(s_meip), .nmi_i(s_nmi),
        .dm_halt_req(s_halt_req), .dm_resume_req(s_resume_req),
        .dm_hart_halted(s_hart_halted), .debug_mode(s_debug_mode),
        .dm_acc_en(s_acc_en), .dm_acc_write(s_acc_write),
        .dm_acc_regno(s_acc_regno), .dm_acc_wdata(s_acc_wdata),
        .dm_acc_rdata(s_acc_rdata), .dm_acc_err(s_acc_err),
        .dbg_pc(s_dbg_pc), .dbg_instr(s_dbg_instr), .dbg_state(s_dbg_state),
        .bp_pred_taken_o(), .bp_pred_target_o(), .bp_pred_slot_o(), .bp_pred_len32_o(),
        .bp_ext_taken_i(s_bp_taken), .bp_ext_target_i(s_bp_target),
        .bp_ext_slot_i(s_bp_slot), .bp_ext_len32_i(s_bp_len32)
    );

    // ----------------------------------------------------------------- outputs
    wire [OW-1:0] m_out = {
        retire_i, trap_i, core_wfi_i,
        ibus_req_i, ibus_addr_i,
        dbus_req_i, dbus_addr_i, dbus_we_i, dbus_wstrb_i, dbus_we_i ? dbus_wdata_i : 32'b0,
        dm_hart_halted_i, debug_mode_i, dm_acc_rdata_i, dm_acc_err_i,
        dbg_pc_i, dbg_instr_i, dbg_state_i
    };
    wire [OW-1:0] s_out = {
        s_retire, s_trap, s_core_wfi,
        s_ibus_req, s_ibus_addr,
        s_dbus_req, s_dbus_addr, s_dbus_we, s_dbus_wstrb, s_dbus_we ? s_dbus_wdata : 32'b0,
        s_hart_halted, s_debug_mode, s_acc_rdata, s_acc_err,
        s_dbg_pc, s_dbg_instr, s_dbg_state
    };

    // main outputs: OFFSET+1 stages, stored inverted
    reg [OW-1:0] m_dly_n [0:OFFSET];
    always @(posedge clk_i) begin
        m_dly_n[0] <= ~m_out;
        for (k = 1; k <= OFFSET; k = k + 1)
            m_dly_n[k] <= m_dly_n[k-1];
    end
    // shadow outputs: one register stage keeps the compare tree off the core's paths
    reg [OW-1:0] s_out_q;
    always @(posedge clk_i) s_out_q <= s_out;

    // ------------------------------------------------------- comparison enable
    // Valid once the shadow has left reset and both sides have refilled their
    // pipelines: OFFSET (shadow release) + 2 cycles; one extra cycle of margin.
    localparam integer CW = OFFSET + 3;
    reg [CW-1:0] cmp_sr;
    always @(posedge clk_i) begin
        if (!resetn_i) cmp_sr <= {CW{1'b0}};
        else           cmp_sr <= {cmp_sr[CW-2:0], 1'b1};
    end
    wire cmp_en = cmp_sr[CW-1] & resetn_i & ~test_mode_i;
    assign cmp_en_o = cmp_en;

    // ----------------------------------------------------------------- selftest
    // Each selftest pulse flips one compared bit; the index walks over all bits so
    // repeated self-tests exercise every XNOR and the whole reduction tree.
    localparam integer SW = $clog2(OW);
    localparam [SW-1:0] LAST = OW[SW-1:0] - 1'b1;
    reg [SW-1:0] st_idx;
    always @(posedge clk_i) begin
        if (!resetn_i)        st_idx <= {SW{1'b0}};
        else if (selftest_i)  st_idx <= (st_idx >= LAST) ? {SW{1'b0}} : st_idx + 1'b1;
    end
    // An out-of-range index (only reachable through a fault) still selects a bit.
    wire [SW-1:0] st_sel = (st_idx > LAST) ? {SW{1'b0}} : st_idx;
    wire [OW-1:0] st_mask;
    generate for (genvar b=0; b<OW; b=b+1) begin : g_selftest
        localparam [SW-1:0] INDEX = b;
        assign st_mask[b] = selftest_i && (st_sel == INDEX);
    end endgenerate

    // ---------------------------------------------------------------- compare
    // m_dly_n holds inverted main data: equal bits give 1 on the XOR.
    wire [OW-1:0] diff     = ~(m_dly_n[OFFSET] ^ s_out_q) ^ st_mask;
    // Use the unmasked difference for containment. A diagnostic injection
    // must neither conceal a real fault nor permanently stop healthy traffic.
    wire [OW-1:0] aligned = ~m_dly_n[OFFSET];
    wire divergence = cmp_en && (aligned != s_out_q);
    wire guard_fault, guard_blocked;
    // Keep the injected comparator observable. OR'ing raw divergence into
    // this reduction makes the walking mask redundant in synthesis.
    wire mismatch = (cmp_en && (|diff)) || guard_fault;
    // Low 102 bits are debug outputs. The 70 bits above are the data port.
    localparam integer DB_LO = 2 + 32 + 1 + 32 + 32 + 3;
    m1b_dcls_guard #(.OFFSET(OFFSET)) u_guard (
        .clk(clk_i), .resetn(resetn_i), .active(main_clk_en_i && !test_mode_i),
        .compare_en(cmp_en), .divergence(divergence),
        .req(dbus_req_i), .payload({dbus_addr_i,dbus_we_i,dbus_wstrb_i,dbus_we_i ? dbus_wdata_i : 32'b0}),
        .checked_req(s_out_q[DB_LO+69]), .checked_payload(s_out_q[DB_LO+:69]),
        .bus_gnt(bus_gnt_i), .cpu_gnt(cpu_gnt_o), .bus_req(bus_req_o),
        .bus_payload({bus_addr_o,bus_we_o,bus_wstrb_o,bus_wdata_o}), .fault(guard_fault), .blocked(guard_blocked)
    );

    // Dual-rail sticky flag: {err_p, ok_n}; 2'b01 = healthy.
    reg err_p, ok_n, err_pulse_q;
    always @(posedge clk_i) begin
        if (!resetn_i) begin
            err_p       <= 1'b0;
            ok_n        <= 1'b1;
            err_pulse_q <= 1'b0;
        end else begin
            err_pulse_q <= mismatch;
            if (mismatch || guard_blocked) begin
                err_p <= 1'b1;
                ok_n  <= 1'b0;
            end else if (err_clr_i) begin
                err_p <= 1'b0;
                ok_n  <= 1'b1;
            end
        end
    end
    assign err_o       = {err_p, ok_n};
    assign err_pulse_o = err_pulse_q;

endmodule
// One outstanding authorization. The CPU holds its request until the real
// downstream grant. No speculative acknowledgement or replay of side effects.
module m1b_dcls_guard #(
    parameter integer OFFSET = 2
)(
    input wire clk, resetn, active, compare_en, divergence,
    input wire req, input wire [68:0] payload,
    input wire checked_req, input wire [68:0] checked_payload,
    input wire bus_gnt,
    output wire cpu_gnt, bus_req, output wire [68:0] bus_payload,
    output wire fault, output reg blocked
);
    // Even-parity state codes prevent a single state upset authorizing a transfer.
    localparam [2:0] IDLE=3'b000, ALIGN=3'b011, OFFER=3'b101, STOP=3'b110;
    reg [2:0] state, next_state;
    reg saved_parity;
    reg count_parity;
    reg [1:0] remaining;
    reg [68:0] saved;
    wire checking = state == ALIGN && remaining == 0 && compare_en;
    wire invalid = checking && (!checked_req || !req || saved != checked_payload ||
                                 saved != payload);
    wire corrupt = (^state) || ((^remaining) != count_parity) ||
                   ((^saved) != saved_parity);
    assign fault = invalid || corrupt;
    assign bus_payload = saved;
    assign bus_req = resetn && state == OFFER && !corrupt;
    assign cpu_gnt = bus_req && bus_gnt;

    // t: snapshot. t+OFFSET+1: both registered vectors represent t.
    // Hold an authorized offer until grant, including under backpressure.
    // A real discrepancy disallows new authorizations until system reset.
    always @* begin
        if (corrupt) next_state = STOP;
        else case (state)
            IDLE: if (blocked || divergence) next_state = STOP;
                  else next_state = (active && req) ? ALIGN : IDLE;
            ALIGN: if (blocked || divergence || invalid) next_state = STOP;
                   else if (remaining != 0) next_state = ALIGN;
                   else next_state = compare_en ? OFFER : IDLE;
            OFFER: if (!bus_gnt) next_state = OFFER;
                   else next_state = (blocked || divergence) ? STOP : IDLE;
            default: next_state = STOP;
        endcase
    end
    always @(posedge clk) begin
        if (!resetn) begin
            state <= IDLE;
            blocked <= 0;
            remaining <= 0;
            saved <= 0;
            saved_parity <= 0;
            count_parity <= 0;
        end else begin
            state <= next_state;
            if (divergence || invalid || corrupt) blocked <= 1;
            if (state == IDLE && next_state == ALIGN) begin
                remaining <= OFFSET[1:0];
                saved <= payload;
                saved_parity <= ^payload;
                count_parity <= ^OFFSET[1:0];
            end else if (state == ALIGN && remaining != 0) begin
                remaining <= remaining - 1'b1;
                count_parity <= ^(remaining - 2'd1);
            end
        end
    end
endmodule
`default_nettype wire
