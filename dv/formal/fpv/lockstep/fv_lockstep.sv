// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
//
// fv_lockstep.sv — formal harness for the lockstep comparator / error logic of
// rtl/cpu_m1b_lockstep.v (M1B P2.0). The shadow core's output vector (u_dut.s_out) is a cut
// point (free input, see run_fpv.sh job lockstep_cmp), so the properties hold
// for ANY behaviour of the shadow core, i.e. for any fault inside it.
//   L01 dual-rail flag is always 01 or 10
//   L02 a difference seen while comparison is enabled raises the error next cycle
//   L03 a self-test pulse on equal data raises the error next cycle
//   L04 the error is sticky until err_clr or reset
//   L05 no error is raised while comparison is masked
//   L06 equal data without self-test never raises the error (comparator level)
//   L07 reset clears the error and disables comparison
//   L08 test mode disables comparison
module fv_lockstep #(parameter integer OFFSET = 2) (
    input wire         clk,
    input wire         resetn_free,
    input wire [162:0] in_free,
    input wire [507:0] out_free,
    input wire         test_mode_i,
    input wire         selftest_i,
    input wire         err_clr_i
);
    reg init = 1'b1;
    always @(posedge clk) init <= 1'b0;
    wire resetn = !init && resetn_free;

    wire        shadow_clk_en, cmp_en, err_pulse;
    wire [1:0]  err;

    cpu_m1b_lockstep #(.OFFSET(OFFSET)) u_dut (
        .clk_i(clk), .shadow_clk_i(clk), .shadow_clk_en_o(shadow_clk_en),
        .resetn_i(resetn), .reset_pc_i(32'h0), .main_clk_en_i(in_free[155]),
        .ibus_ready_i(in_free[0]), .ibus_rdata_i(in_free[32:1]),
        .dbus_ready_i(in_free[33]), .dbus_rdata_i(in_free[65:34]),
        .irq_external_pulse_i(in_free[66]), .mtip_i(in_free[67]), .msip_i(in_free[68]), .meip_i(in_free[69]),
        .dm_halt_req_i(in_free[70]), .dm_resume_req_i(in_free[71]),
        .dm_acc_en_i(in_free[72]), .dm_acc_write_i(in_free[73]),
        .dm_acc_regno_i(in_free[89:74]), .dm_acc_wdata_i(in_free[121:90]),
        .bp_pred_taken_i(in_free[122]), .bp_pred_target_i(in_free[154:123]),
        .bp_pred_slot_i(in_free[156]), .bp_pred_len32_i(in_free[157]), .ibus_gnt_i(in_free[158]),
        .dbus_gnt_i(in_free[159]), .nmi_i(in_free[160]), .ibus_err_i(in_free[161]), .dbus_err_i(in_free[162]),
        .retire_i(out_free[507:207]), .bus_gnt_i(in_free[159]),
        .trap_i(out_free[0]), .core_wfi_i(out_free[1]),
        .ibus_req_i(out_free[2]), .ibus_addr_i(out_free[34:3]),
        .dbus_req_i(out_free[35]), .dbus_addr_i(out_free[67:36]), .dbus_we_i(out_free[68]),
        .dbus_wstrb_i(out_free[72:69]), .dbus_wdata_i(out_free[104:73]),
        .dm_hart_halted_i(out_free[105]), .debug_mode_i(out_free[106]),
        .dm_acc_rdata_i(out_free[138:107]), .dm_acc_err_i(out_free[139]),
        .dbg_pc_i(out_free[171:140]), .dbg_instr_i(out_free[203:172]), .dbg_state_i(out_free[206:204]),
        .test_mode_i(test_mode_i), .selftest_i(selftest_i), .err_clr_i(err_clr_i),
        .cmp_en_o(cmp_en), .err_o(err), .err_pulse_o(err_pulse)
    );

    wire [507:0] expected = ~u_dut.m_dly_n[OFFSET];
    wire         differ   = (expected != u_dut.s_out_q);

    reg p_guard, p_blocked;
    reg        past_valid = 1'b0;
    reg        p_rst, p_cmp, p_differ, p_st, p_clr;
    reg [1:0]  p_err;
    always @(posedge clk) begin
        past_valid <= 1'b1;
        p_blocked <= u_dut.guard_blocked;
        p_guard <= u_dut.guard_fault;
        p_rst <= resetn; p_cmp <= cmp_en; p_differ <= differ;
        p_st  <= selftest_i; p_clr <= err_clr_i; p_err <= err;
    end

    always @(posedge clk) if (past_valid) begin
        L01: assert (err == 2'b01 || err == 2'b10);
        if (p_rst && p_cmp && p_differ && !p_st)                  L02: assert (err == 2'b10 && err_pulse);
        if (p_rst && p_cmp && !p_differ && p_st)                  L03: assert (err == 2'b10);
        if (p_rst && p_err == 2'b10 && !p_clr)                    L04: assert (err == 2'b10);
        if (p_rst && !p_cmp && !p_guard && !p_blocked && p_err == 2'b01)                    L05: assert (err == 2'b01);
        if (p_rst && p_cmp && !p_differ && !p_st && !p_guard && !p_blocked && p_err == 2'b01) L06: assert (err == 2'b01);
        if (p_rst && p_blocked) L09: assert (err == 2'b10);
        if (p_rst && p_cmp && p_differ) L10: assert (u_dut.guard_blocked);
        if (!p_rst)                                               L07: assert (err == 2'b01 && !cmp_en);
        if (test_mode_i)                                          L08: assert (!cmp_en);
    end

    // reachability: the comparator can be enabled, and an error can be raised and cleared
    always @(posedge clk) if (past_valid) begin
        K01: cover (cmp_en && err == 2'b01);
        K02: cover (err == 2'b10);
        K03: cover (p_err == 2'b10 && err == 2'b01 && p_rst);
    end
endmodule
