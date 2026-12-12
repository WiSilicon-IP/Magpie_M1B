// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// rfu.v — Register File Unit
// -----------------------------------------------------------------------------
// 4R2W register file. The optional younger slot is tied off in single issue.
// W forwards the youngest matching destination to each X source.
`include "def.vh"

module rfu #(parameter integer RF_LATCH = 0, parameter integer DBG_PARALLEL = 0) (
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

    wire [31:0] regs [0:31];
    generate if (RF_LATCH == 0) begin : g_ff
        reg [31:0] bank [0:31];
        for (genvar j = 0; j < 32; j = j+1) assign regs[j] = bank[j];

        // synopsys translate_off
        integer i;
        initial begin
            for (i = 0; i < 32; i = i + 1)
                bank[i] = 32'h0;
        end
        // synopsys translate_on

        // v1.4 reset-all (lockstep): every register is cleared by reset, so two cores
        // leave reset in the same state. x0 writes are ignored (architectural x0=0).
        wire debug_w = dbg_acc_en && dbg_acc_write && dbg_acc_idx != 0;
        for (genvar r = 0; r < 32; r = r+1) begin : g_row
            // A nonzero debug write owns both ports. Otherwise both slots
            // can write distinct rows and the younger slot wins a collision.
            always @(posedge clk) begin
                if (!resetn)
                    bank[r] <= 32'h0;
                else if (debug_w) begin
                    if (dbg_acc_idx == r) bank[r] <= dbg_acc_wdata;
                end else if (y_we && yd_idx == r && r != 0)
                    bank[r] <= yd_data;
                else if (we && rd_idx == r && r != 0)
                    bank[r] <= rd_data;
            end
        end

    end else begin : g_latch
        // Sample both data ports at the edge. The younger write wins a WAW.
        // A debug write to x0 must not mask otherwise valid writebacks.
`ifdef SYNTHESIS
`ifndef M1B_ICG_CELL
        M1B_LATCH_REQUIRES_TECHNOLOGY_ICG missing_icg();
`endif
`endif
        wire debug_w = dbg_acc_en && dbg_acc_write && (dbg_acc_idx != 0);
        reg [31:0] main_q, young_q;
        reg [4:0] young_addr;
        always @(posedge clk) begin
            if (!resetn || debug_w || we)
                main_q <= !resetn ? 0 : debug_w ? dbg_acc_wdata : rd_data;
            if (!resetn || debug_w || y_we)
                young_q <= !resetn ? 0 : debug_w ? dbg_acc_wdata : yd_data;
            young_addr <= (resetn && !debug_w && y_we) ? yd_idx : 0;
        end
        assign regs[0] = 0;
        for (genvar i=1;i<32;i++) begin : row
            wire wr = !resetn || (debug_w ? dbg_acc_idx==i :
                        (we && rd_idx==i) || (y_we && yd_idx==i));
            wire gate;
`ifdef M1B_ICG_CELL
            `M1B_ICG_CELL cg_gate (.CP(clk), .E(wr), .TE(1'b0), .Q(gate));
`else
            // Event simulation only. Hold the gate enable stable while clk is high.
            reg en_gate;
            always @(*) if (!clk) en_gate <= wr;
            assign gate = clk && en_gate;
`endif
            reg [31:0] word;
            always @(*) if (gate) word <= young_addr==i ? young_q : main_q;
            assign regs[i]=word;
        end
    end endgenerate

    // x0 read返回 0；其餘讀對應 entry
    assign rs1_data = (rs1_idx == 5'd0) ? 32'h0 : regs[rs1_idx];
    assign rs2_data = (rs2_idx == 5'd0) ? 32'h0 : regs[rs2_idx];
    assign ys1_data = ys1_idx == 0 ? 0 : regs[ys1_idx];
    assign ys2_data = ys2_idx == 0 ? 0 : regs[ys2_idx];
    generate if (DBG_PARALLEL != 0) begin : g_debug_parallel
        wire [31:1] select;
        for (genvar r = 1; r < 32; r = r+1)
            assign select[r] = dbg_acc_idx == r;
        for (genvar b = 0; b < 32; b = b+1) begin : g_bit
            wire [31:1] column;
            for (genvar k = 1; k < 32; k = k+1)
                assign column[k] = regs[k][b];
            assign dbg_acc_rdata[b] = |(column & select);
        end
    end else begin : g_debug_index
        assign dbg_acc_rdata = (dbg_acc_idx == 5'd0) ? 32'h0 : regs[dbg_acc_idx];
    end endgenerate

endmodule
