// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Lint/coverage waivers in this file: owner integration lane, reviewed 2026-11-26.
// =============================================================================
// bmu.v — Bit-Manipulation Unit: Zba + Zbb + Zbs + Zicond (M1A A2, ADR-0026)
// -----------------------------------------------------------------------------
// Pure combinational, single-cycle at EX — pipeline behavior identical to the
// base ALU (EX/MEM forwardable, WB_SEL_ALU writeback). Kept as a SEPARATE unit
// (own 5-bit bmu_op) so the heavy logic (clz/ctz/cpop, rotate, byte-reverse)
// stays OUT of the base ALU case mux: core.v muxes
//   ex_result = id_is_bmu ? bmu_result : alu_result
// — one 2:1 mux on the EX writeback path (per-sub-phase DC smoke guards it).
//
// op_b semantics follow the ISA: register form takes rs2 (forwarded), immediate
// forms (rori/bclri/bexti/binvi/bseti) take the shamt/imm already placed on
// op_b by the IDU/operand mux; unary Zbb ops (clz/ctz/cpop/sext/zext/orc.b/
// rev8) ignore op_b.
// =============================================================================

`include "def.vh"

module bmu (
    input  [31:0] op_a,
    input  [31:0] op_b,
    input  [ 4:0] bmu_op,
    output reg [31:0] result
);

    wire [4:0] sh = op_b[4:0];

    // ---- count leading / trailing zeros, popcount ----
    // Keep the loop index integer and the unrolled count six bits wide.
    function [5:0] f_clz;
        input [31:0] x;
        integer k; reg [5:0] pos;
        begin
            f_clz = 6'd32;
            pos = 6'd0;
            for (k = 0; k < 32; k = k + 1) begin
                if (x[31 - k] && f_clz == 6'd32)
                    f_clz = pos;
                pos = pos + 6'd1;
            end
        end
    endfunction

    function [5:0] f_ctz;
        input [31:0] x;
        integer k; reg [5:0] pos;
        begin
            f_ctz = 6'd32;
            pos = 6'd0;
            for (k = 0; k < 32; k = k + 1) begin
                if (x[k] && f_ctz == 6'd32)
                    f_ctz = pos;
                pos = pos + 6'd1;
            end
        end
    endfunction

    function [5:0] f_cpop;
        input [31:0] x;
        integer i;
        begin
            f_cpop = 6'd0;
            for (i = 0; i <= 31; i = i + 1)
                f_cpop = f_cpop + {5'b0, x[i]};
        end
    endfunction

    // ---- rotate / byte ops ----
    // ROL(n) = ROR(-n mod 32). Both directions use one rotation network.
    wire [4:0] rot_amount = (bmu_op == `BMU_ROL) ? (5'd0 - sh) : sh;
    wire [63:0] rotated = {op_a, op_a} >> rot_amount;
    wire [31:0] addend = (bmu_op == `BMU_SH1ADD) ? (op_a << 1) :
                         (bmu_op == `BMU_SH2ADD) ? (op_a << 2) : (op_a << 3);
    wire [31:0] rev8_o = {op_a[7:0], op_a[15:8], op_a[23:16], op_a[31:24]};
    wire [31:0] orcb_o = { {8{|op_a[31:24]}}, {8{|op_a[23:16]}},
                           {8{|op_a[15:8]}},  {8{|op_a[7:0]}} };

    // ---- comparisons (min/max share) ----
    wire lt_s = ($signed(op_a) < $signed(op_b));
    wire lt_u = (op_a < op_b);

    // ---- single-bit ops ----
    wire [31:0] bitmask = 32'h1 << sh;

    always @* begin
        case (bmu_op)
            `BMU_SH1ADD, `BMU_SH2ADD, `BMU_SH3ADD: result = addend + op_b;
            `BMU_ANDN   : result = op_a & ~op_b;
            `BMU_ORN    : result = op_a | ~op_b;
            `BMU_XNOR   : result = ~(op_a ^ op_b);
            `BMU_CLZ    : result = {26'b0, f_clz(op_a)};
            `BMU_CTZ    : result = {26'b0, f_ctz(op_a)};
            `BMU_CPOP   : result = {26'b0, f_cpop(op_a)};
            `BMU_MIN    : result = lt_s ? op_a : op_b;
            `BMU_MINU   : result = lt_u ? op_a : op_b;
            `BMU_MAX    : result = lt_s ? op_b : op_a;
            `BMU_MAXU   : result = lt_u ? op_b : op_a;
            `BMU_SEXTB  : result = {{24{op_a[7]}},  op_a[7:0]};
            `BMU_SEXTH  : result = {{16{op_a[15]}}, op_a[15:0]};
            `BMU_ZEXTH  : result = {16'b0, op_a[15:0]};
            `BMU_ROL, `BMU_ROR: result = rotated[31:0];
            `BMU_ORCB   : result = orcb_o;
            `BMU_REV8   : result = rev8_o;
            `BMU_BCLR   : result = op_a & ~bitmask;
            `BMU_BEXT   : result = {31'b0, op_a[sh]};
            `BMU_BINV   : result = op_a ^ bitmask;
            `BMU_BSET   : result = op_a | bitmask;
            `BMU_CZEQZ  : result = (op_b == 32'b0) ? 32'b0 : op_a;  // czero.eqz
            `BMU_CZNEZ  : result = (op_b != 32'b0) ? 32'b0 : op_a;  // czero.nez
            /* verilator coverage_off */ // waiver: CS-COV-1: bmu_op is only driven with defined codes when is_bmu, default arm is defensive
            default     : result = 32'h0;
            // verilator coverage_on
        endcase
    end

endmodule
