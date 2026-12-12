// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_tb_pkg.sv -- shared AXI4 testbench types and helpers (bus line, M3)
// =============================================================================
`ifndef AXI_TB_PKG_SV
`define AXI_TB_PKG_SV

package axi_tb_pkg;

    localparam logic [1:0] FIXED = 2'b00, INCR = 2'b01, WRAP = 2'b10;
    localparam logic [1:0] OKAY = 2'b00, EXOKAY = 2'b01, SLVERR = 2'b10, DECERR = 2'b11;

    // deterministic power-on content of every memory model in the bus TBs
    function automatic logic [7:0] default_byte(logic [31:0] a);
        return a[7:0] ^ a[15:8] ^ a[23:16] ^ a[31:24] ^ 8'hA5;
    endfunction

    // address of beat i of a burst (AMBA AXI4 A3.4.1)
    function automatic logic [31:0] beat_addr(logic [31:0] a, logic [7:0] len,
                                              logic [2:0] size, logic [1:0] burst, int i);
        logic [31:0] nbytes, aligned, wrap_len, lower;
        nbytes  = 32'd1 << size;
        aligned = a & ~(nbytes - 1);
        case (burst)
            FIXED: return a;
            INCR:  return (i == 0) ? a : aligned + i * nbytes;
            default: begin
                wrap_len = nbytes * (len + 1);
                lower    = a & ~(wrap_len - 1);
                return lower + ((a - lower + i * nbytes) % wrap_len);
            end
        endcase
    endfunction

    // byte lanes (4-byte bus) carried by a beat at address ba with size sz
    function automatic logic [3:0] beat_lanes(logic [31:0] ba, logic [2:0] sz);
        logic [3:0] m;
        int lo, hi;
        lo = ba[1:0];
        hi = ((ba >> sz) << sz) + (1 << sz) - 1;   // last byte of the size container
        hi = hi & 3;
        m = '0;
        for (int b = 0; b < 4; b++) if (b >= lo && b <= hi) m[b] = 1'b1;
        return m;
    endfunction

    function automatic string resp_s(logic [1:0] r);
        case (r) OKAY: return "OKAY"; EXOKAY: return "EXOKAY";
                 SLVERR: return "SLVERR"; default: return "DECERR"; endcase
    endfunction

    // ------------------------------------------------------------------
    // one AXI transaction (request + response + expectation)
    // ------------------------------------------------------------------
    class axi_txn;
        static int unsigned next_uid = 0;
        int unsigned  uid;
        int           mst;            // issuing master index
        bit           is_wr;
        logic [7:0]   id;
        logic [31:0]  addr;
        logic [7:0]   len;
        logic [2:0]   size;
        logic [1:0]   burst;
        logic [2:0]   prot;
        logic [31:0]  wdata[$];
        logic [3:0]   wstrb[$];
        // results
        logic [1:0]   bresp;
        logic [31:0]  rdata[$];
        logic [1:0]   rresp[$];
        bit           done;
        // expectations (filled by the scoreboard at issue time)
        logic [1:0]   exp_bresp;
        logic [31:0]  exp_rdata[$];
        logic [3:0]   exp_rmask[$];   // lanes to compare
        logic [1:0]   exp_rresp[$];
        time          t_issue, t_done;

        function new();
            uid = next_uid++;
        endfunction

        function string sprint();
            return $sformatf("#%0d m%0d %s id=%0h addr=%08h len=%0d size=%0d burst=%0d",
                             uid, mst, is_wr ? "WR" : "RD", id, addr, len, size, burst);
        endfunction
    endclass

endpackage

`endif
