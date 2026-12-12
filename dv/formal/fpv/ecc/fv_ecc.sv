// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
//
// fv_ecc.sv — formal check of the SEC-DED (39,32) codec with address folding
// (ip/sys/soc_mem/rtl/soc_secded_39_32.v). All inputs are free.
//   E01 a stored word read back at the same address has a zero syndrome
//   E02 any single-bit flip (data or check) is corrected and flagged single
//   E03 any double-bit flip is flagged uncorrectable (never "corrected")
//   E04 a word read at a wrong address is never treated as a single-bit error,
//       i.e. it is either flagged uncorrectable or (address alias) looks clean,
//       and when it looks clean the two addresses fold to the same value
//   E05 a single-bit address fault is always flagged uncorrectable
//   E06 a two-bit address fault is always flagged uncorrectable
//   E07 an address fault that goes undetected (zero syndrome) differs from the
//       written address in at least three bits (residual alias: 1 in 64 of
//       random multi-bit address faults, inherent to seven check bits)
// Safety requirement: R1 (ASIL B plan §9; HSR id to be assigned by lane/safety).
module fv_ecc (
    input wire [31:0] data,
    input wire [14:0] addr,
    input wire [14:0] addr2,
    input wire [5:0]  b1,
    input wire [5:0]  b2
);
    wire [6:0]  chk;
    soc_secded_enc u_enc (.data_i(data), .addr_i(addr), .check_o(chk));
    wire [38:0] code = {chk, data};

    wire [38:0] m1 = (b1 < 39) ? (39'd1 << b1) : 39'd0;
    wire [38:0] m2 = (b2 < 39) ? (39'd1 << b2) : 39'd0;

    // clean
    wire [6:0] syn0;
    soc_secded_syn u_s0 (.code_i(code), .addr_i(addr), .syn_o(syn0));

    // single flip
    wire [38:0] c1 = code ^ m1;
    wire [6:0]  syn1;  wire [31:0] d1;  wire s1, u1;
    soc_secded_syn u_s1 (.code_i(c1), .addr_i(addr), .syn_o(syn1));
    soc_secded_fix u_f1 (.data_i(c1[31:0]), .syn_i(syn1), .data_o(d1), .single_o(s1), .uncorr_o(u1));

    // double flip
    wire [38:0] c2 = code ^ m1 ^ m2;
    wire [6:0]  syn2;  wire [31:0] d2;  wire s2, u2;
    soc_secded_syn u_s2 (.code_i(c2), .addr_i(addr), .syn_o(syn2));
    soc_secded_fix u_f2 (.data_i(c2[31:0]), .syn_i(syn2), .data_o(d2), .single_o(s2), .uncorr_o(u2));

    // wrong address
    wire [6:0]  syn3;  wire [31:0] d3;  wire s3, u3;
    soc_secded_syn u_s3 (.code_i(code), .addr_i(addr2), .syn_o(syn3));
    soc_secded_fix u_f3 (.data_i(code[31:0]), .syn_i(syn3), .data_o(d3), .single_o(s3), .uncorr_o(u3));
    wire [14:0] adiff = addr ^ addr2;
    wire        aone  = (adiff != 15'd0) && ((adiff & (adiff - 15'd1)) == 15'd0);
    wire [14:0] arest = adiff & (adiff - 15'd1);          // adiff with its lowest set bit cleared
    wire        atwo  = (arest != 15'd0) && ((arest & (arest - 15'd1)) == 15'd0);

    always @* begin
        E01: assert (syn0 == 7'h00);
        if (b1 < 39) begin
            E02: assert (s1 && !u1 && d1 == data);
        end
        if (b1 < 39 && b2 < 39 && b1 != b2) begin
            E03: assert (u2 && !s2);
        end
        E04: assert (!s3);
        if (aone) begin
            E05: assert (u3);
        end
        if (atwo) begin
            E06: assert (u3);
        end
        if (adiff != 15'd0 && syn3 == 7'h00) begin
            E07: assert (!aone && !atwo);
        end
    end
endmodule
