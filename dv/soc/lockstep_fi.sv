// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Single-event-upset injector for the LOCKSTEP=1 SoC testbench (M1B P2.0, cpu_m1b_lockstep).
//   +fi_t=<cycle> +fi_sel=<target> +fi_bit=<bit> +fi_idx=<array index>
// One bit of one register is flipped once, just after a clock edge. Same target groups as
// the v1.x injector: 0..7 main core, 8..11 main BTB (expected safe: a wrong prediction is
// corrected at execution), 12..19 shadow core, 20..21 lockstep delay lines.
`timescale 1ns/1ps
`define M  tb_magpie_soc.dut.u_cpu.u_core
`define S  tb_magpie_soc.dut.g_lockstep.u_lockstep.u_shadow.u_core
`define L  tb_magpie_soc.dut.g_lockstep.u_lockstep
`define BP `M.g_word.g_btb.u_bp_fa
module lockstep_fi;
    integer fi_t = -1, fi_sel = 0, fi_bit = 0, fi_idx = 1, cyc = 0;
    reg [31:0] m32;
    initial begin
        void'($value$plusargs("fi_t=%d", fi_t));
        void'($value$plusargs("fi_sel=%d", fi_sel));
        void'($value$plusargs("fi_bit=%d", fi_bit));
        void'($value$plusargs("fi_idx=%d", fi_idx));
    end
    always @(posedge tb_magpie_soc.clk) begin
        cyc <= cyc + 1;
        if (cyc == fi_t) begin
            #1;
            m32 = 32'h1 << (fi_bit % 32);
            case (fi_sel)
                0:  `M.g_word.u_fetch.fa       = `M.g_word.u_fetch.fa ^ (30'b1 << (fi_bit % 30));
                1:  `M.w_result         = `M.w_result ^ m32;
                2:  `M.u_rf.g_ff.bank[1 + fi_idx % 31] = `M.u_rf.g_ff.bank[1 + fi_idx % 31] ^ m32;
                3:  `M.x_pc             = `M.x_pc ^ m32;
                4:  `M.w_rd             = `M.w_rd ^ (5'd1 << (fi_bit % 5));
                5:  `M.w_pc             = `M.w_pc ^ m32;
                6:  `M.w_valid          = ~`M.w_valid;
                7:  `M.x_instr          = `M.x_instr ^ m32;
                8:  `BP.target[fi_idx % 16] = `BP.target[fi_idx % 16] ^ (31'b1 << (fi_bit % 31));
                9:  `BP.cnt[fi_idx % 16]    = `BP.cnt[fi_idx % 16] ^ (2'b1 << (fi_bit % 2));
                10: `BP.valid[fi_idx % 16]  = ~`BP.valid[fi_idx % 16];
                11: `BP.tag[fi_idx % 16]    = `BP.tag[fi_idx % 16] ^ (32'b1 << (fi_bit % $bits(`BP.tag[0])));
                12: `S.g_word.u_fetch.fa       = `S.g_word.u_fetch.fa ^ (30'b1 << (fi_bit % 30));
                13: `S.w_result         = `S.w_result ^ m32;
                14: `S.u_rf.g_ff.bank[1 + fi_idx % 31] = `S.u_rf.g_ff.bank[1 + fi_idx % 31] ^ m32;
                15: `S.x_pc             = `S.x_pc ^ m32;
                16: `S.w_rd             = `S.w_rd ^ (5'd1 << (fi_bit % 5));
                17: `S.w_pc             = `S.w_pc ^ m32;
                18: `S.w_valid          = ~`S.w_valid;
                19: `S.x_instr          = `S.x_instr ^ m32;
                20: `L.in_dly_n[0][fi_bit % 163] = ~`L.in_dly_n[0][fi_bit % 163];
                21: `L.m_dly_n[1][fi_bit % 508]  = ~`L.m_dly_n[1][fi_bit % 508];
                default: ;
            endcase
            $display("FI_INJECT cyc=%0d sel=%0d bit=%0d idx=%0d", cyc, fi_sel, fi_bit, fi_idx);
        end
    end
endmodule
