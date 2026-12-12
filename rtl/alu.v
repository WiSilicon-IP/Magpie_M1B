// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Lint/coverage waivers in this file: owner integration lane, reviewed 2026-11-26.
// =============================================================================
// alu.v — Arithmetic / Logic Unit (純組合，含 barrel shifter)
// -----------------------------------------------------------------------------
// 12 種運算，由 4-bit alu_op 選擇 (定義在 def.vh)：
//   ADD / SUB / AND / OR / XOR / SLL / SRL / SRA / SLT / SLTU / SEQ / COPY_B
//
// Keep branch comparators independent of the result mux and arithmetic mode.
`include "def.vh"

module alu #(parameter integer CARRY_SELECT = 0) (
    input  [31:0] op_a,
    input  [31:0] op_b,
    input  [ 3:0] alu_op,
    output reg [31:0] result,
    // lab08e v2: fast branch path — expose comparators directly so core.v
    // can bypass the 32-bit result case mux (saves ~2 LUT6 on branch_taken path)
    output wire       cmp_eq,
    output wire       cmp_lt_s,
    output wire       cmp_lt_u
);

    // One adder for ADD/SUB. Keep comparisons valid for every alu_op.
    wire sub = alu_op == `ALU_SUB;
    wire [31:0] rhs = op_b ^ {32{sub}};
    wire [31:0] arithmetic;
    generate if (CARRY_SELECT != 0) begin : g_csel
        // Compute both high halves while the low half resolves its carry.
        wire [16:0] lo = {1'b0,op_a[15:0]} + {1'b0,rhs[15:0]} + {16'b0,sub};
        wire [15:0] hi0 = op_a[31:16] + rhs[31:16];
        wire [15:0] hi1 = op_a[31:16] + rhs[31:16] + 16'd1;
        assign arithmetic = {lo[16] ? hi1 : hi0, lo[15:0]};
    end else begin : g_add
        assign arithmetic = op_a + rhs + {31'b0, sub};
    end endgenerate
    wire lt_u = op_a < op_b;
    wire lt_s = (op_a[31] ^ op_b[31]) ? op_a[31] : lt_u;
    wire eq = op_a == op_b;

    assign cmp_eq   = eq;
    assign cmp_lt_s = lt_s;
    assign cmp_lt_u = lt_u;

    // Reverse both ends of a single right shifter for SLL.
    function automatic [31:0] reverse_bits(input [31:0] value);
        integer i;
        for (i = 0; i < 32; i = i + 1)
            reverse_bits[i] = value[31-i];
    endfunction
    wire left = alu_op == `ALU_SLL;
    wire [31:0] shift_in = left ? reverse_bits(op_a) : op_a;
    wire signed [32:0] extended = {(alu_op == `ALU_SRA) && op_a[31], shift_in};
    wire [32:0] shifted = extended >>> op_b[4:0];
    wire [31:0] shift_result = left ? reverse_bits(shifted[31:0]) : shifted[31:0];

    always @* begin
        case (alu_op)
            `ALU_ADD, `ALU_SUB: result = arithmetic;
            `ALU_AND    : result = op_a & op_b;
            `ALU_OR     : result = op_a | op_b;
            `ALU_XOR    : result = op_a ^ op_b;
            `ALU_SLL, `ALU_SRL, `ALU_SRA: result = shift_result;
            `ALU_SLT    : result = {31'b0, lt_s};
            `ALU_SLTU   : result = {31'b0, lt_u};
            `ALU_SEQ    : result = {31'b0, eq};
            `ALU_COPY_B : result = op_b;
            /* verilator coverage_off */ // waiver: CS-COV-1: alu_op is always a decoded legal code, default arm is defensive
            default     : result = 32'h0;
            // verilator coverage_on
        endcase
    end

endmodule
