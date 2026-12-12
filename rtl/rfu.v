// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// rfu.v — Register File Unit
// -----------------------------------------------------------------------------
// 4R2W register file. The optional younger slot is tied off in single issue.
// W forwards the youngest matching destination to each X source.
`include "def.vh"

module rfu (
    input         clk,
    input         resetn,         // active-low; holds x0 (regs[0]) at 0 architecturally
    // Read port 1
    input  [ 4:0] rs1_idx,
    output [31:0] rs1_data,
    // Read port 2
    input  [ 4:0] rs2_idx,
    output [31:0] rs2_data,
    // Younger slot. Its write wins a same-destination collision.
    input [4:0]  ys1_idx, ys2_idx, yd_idx,
    output [31:0] ys1_data, ys2_data,
    input y_we,
    input [31:0] yd_data,
    // Write port (同步)
    input         we,
    input  [ 4:0] rd_idx,
    input  [31:0] rd_data,

    // Debug abstract GPR access (ADR-0021; active only while core is halted)
    input         dbg_acc_en,
    input         dbg_acc_write,
    input  [ 4:0] dbg_acc_idx,
    input  [31:0] dbg_acc_wdata,
    output [31:0] dbg_acc_rdata
);

    reg [31:0] regs [0:31];

    integer i;
    initial begin
        for (i = 0; i < 32; i = i + 1)
            regs[i] = 32'h0;
    end

    // x0 read返回 0；其餘讀對應 entry
    assign rs1_data = (rs1_idx == 5'd0) ? 32'h0 : regs[rs1_idx];
    assign rs2_data = (rs2_idx == 5'd0) ? 32'h0 : regs[rs2_idx];
    assign ys1_data = ys1_idx == 0 ? 0 : regs[ys1_idx];
    assign ys2_data = ys2_idx == 0 ? 0 : regs[ys2_idx];
    assign dbg_acc_rdata = (dbg_acc_idx == 5'd0) ? 32'h0 : regs[dbg_acc_idx];

    // v1.4 reset-all (lockstep): every register is cleared by reset, so two cores
    // leave reset in the same state. x0 writes are ignored (architectural x0=0).
    integer r;
    always @(posedge clk) begin
        if (!resetn) begin
            for (r = 0; r < 32; r = r + 1)
                regs[r] <= 32'h0;
        end else if (dbg_acc_en && dbg_acc_write && dbg_acc_idx != 5'd0)
            regs[dbg_acc_idx] <= dbg_acc_wdata;
        else begin
            if (we && rd_idx != 0) regs[rd_idx] <= rd_data;
            if (y_we && yd_idx != 0) regs[yd_idx] <= yd_data;
        end
    end

endmodule
