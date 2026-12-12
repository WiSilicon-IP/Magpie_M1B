// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Optional retire trace for debugging firmware on the SoC TB: +trace
module sw_trace;
  integer fd = 0;
  initial if ($test$plusargs("trace")) fd = $fopen("trace.log", "w");
  always @(posedge tb_magpie_soc.clk)
    if (fd != 0 && tb_magpie_soc.dut.u_cpu.u_core.wb_instr_retired && !tb_magpie_soc.dut.u_cpu.u_core.core_mem_stall)
      $fdisplay(fd, "%0d %h %h rd_we=%b rd=%0d wd=%h", tb_magpie_soc.cycles,
        tb_magpie_soc.dut.u_cpu.u_core.ex_wb_pc_r, tb_magpie_soc.dut.u_cpu.u_core.ex_wb_instr_r,
        tb_magpie_soc.dut.u_cpu.u_core.rfu_we, tb_magpie_soc.dut.u_cpu.u_core.rfu_wr_idx, tb_magpie_soc.dut.u_cpu.u_core.rfu_wr_data);
endmodule
