// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// -----------------------------------------------------------------------------
// tb_rom_ecc.sv -- checks a 39-bit ROM image from sw/tools/rom_ecc.py against
// the RTL SEC-DED encoder/syndrome (ip/sys/soc_mem/rtl/soc_secded_39_32.v):
// every word must have syndrome 0 at its own address, and (sanity) a non-zero
// syndrome at the next address.  +img=<file> +words=<n>
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_rom_ecc;
  reg  [38:0] img [0:32767];
  reg  [38:0] code;
  reg  [14:0] addr, addr2;
  wire [6:0]  syn, syn2;
  string      file = "rom.ecc.hex";
  integer     words = 4096, i, bad = 0, alias0 = 0;
  soc_secded_syn u_syn  (.code_i(code), .addr_i(addr),  .syn_o(syn));
  soc_secded_syn u_syn2 (.code_i(code), .addr_i(addr2), .syn_o(syn2));
  initial begin
    void'($value$plusargs("img=%s", file));
    void'($value$plusargs("words=%d", words));
    for (i = 0; i < words; i = i + 1) img[i] = 39'bx;
    $readmemh(file, img, 0, words - 1);
    for (i = 0; i < words; i = i + 1) begin
      code = img[i]; addr = i[14:0]; addr2 = i[14:0] + 15'd1; #1;
      if ($isunknown(code) || syn !== 7'h00) begin
        bad = bad + 1;
        if (bad <= 5) $display("ROM_ECC_BAD word=%0d code=%h syn=%h", i, code, syn);
      end
      if (syn2 === 7'h00) alias0 = alias0 + 1;
    end
    $display("ROM_ECC_CHECK file=%s words=%0d bad=%0d next_addr_zero_syndrome=%0d", file, words, bad, alias0);
    $display(bad == 0 ? "RESULT PASS" : "RESULT FAIL");
    $finish;
  end
endmodule
