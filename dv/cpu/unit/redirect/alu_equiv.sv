// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
module alu_equiv(input [31:0] a,b, input [3:0] op, output match);
    wire [34:0] ref_y, fast_y;
    alu ref_alu(a,b,op,ref_y[31:0],ref_y[32],ref_y[33],ref_y[34]);
    alu #(.CARRY_SELECT(1)) fast_alu(a,b,op,fast_y[31:0],fast_y[32],fast_y[33],fast_y[34]);
    assign match = ref_y == fast_y;
endmodule
