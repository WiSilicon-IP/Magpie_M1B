// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Lockstep monitor for tb_magpie_soc (second simulation top, LOCKSTEP=1 builds only).
// Prints LOCKSTEP_ERR on the first cycle the dual-rail flag asserts 2'b10, reports invalid rail values, and prints a
// LOCKSTEP_SUMMARY line with the number of compared cycles at the end of the test.
`timescale 1ns/1ps
module lockstep_mon;
    integer cmp_cycles = 0, err_cycles = 0, gated = 0;
    reg invalid_reported = 0;
    reg reported = 0;
    always @(posedge tb_magpie_soc.clk) begin
        if (tb_magpie_soc.dut.g_lockstep.u_lockstep.cmp_en_o) cmp_cycles <= cmp_cycles + 1;
        if (!tb_magpie_soc.dut.g_lockstep.shadow_clk_en) gated <= gated + 1;
        if (tb_magpie_soc.dut.sys_rst_n && tb_magpie_soc.dut.safety_err_o === 2'b10) begin
            err_cycles <= err_cycles + 1;
            if (!reported) begin
                reported <= 1;
                $display("LOCKSTEP_ERR t=%0t safety_err_o=%b diff=%h", $time,
                         tb_magpie_soc.dut.safety_err_o, tb_magpie_soc.dut.g_lockstep.u_lockstep.diff);
            end
        end else if (tb_magpie_soc.dut.sys_rst_n &&
                     tb_magpie_soc.dut.safety_err_o !== 2'b01 && !invalid_reported) begin
            invalid_reported <= 1;
            $display("LOCKSTEP_INVALID_RAIL t=%0t safety_err_o=%b", $time,
                     tb_magpie_soc.dut.safety_err_o);
        end
    end
    final $display("LOCKSTEP_SUMMARY cmp_cycles=%0d err_cycles=%0d shadow_gated_cycles=%0d", cmp_cycles, err_cycles, gated);
endmodule
