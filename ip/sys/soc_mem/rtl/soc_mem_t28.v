// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// soc_mem_t28 -- SoC ROM / SRAM on the register bus, built from single-port
//   synchronous memory banks (28 nm compiler macros or behavioural models).
//
// Register-bus contract (same signals as soc/rtl/soc_mem.v):
//   en=1, wstrb==0 : read.  rdata is valid ONE cycle later (READ_LATENCY=1):
//                    the bank latches the address on this rising edge.
//   en=1, wstrb!=0 : write, committed on this rising edge, byte enables wstrb.
//   READ_ONLY=1    : writes are not performed and err=1 in the write cycle
//                    (-> AXI SLVERR). Reads never return err.
//   Pair with axi4_to_reg #(.READ_LATENCY(1)).
//
// Banking: WORDS / BANK_WORDS banks, bank = upper word-index bits. Only the
//   addressed bank is enabled (CEB) per access; rdata is muxed with the bank
//   index registered at the read.
//
// Cell selection (macro pins: SRAM CLK CEB WEB A D BWEB AWT SLP SD Q,
//                             ROM  CLK CEB A SLP RTSEL PTSEL TRB Q):
//   default                 : magpie_spram_model / magpie_sprom_model
//   `MAGPIE_T28_MACROS      : `MAGPIE_SRAM_CELL for RAM banks, and for ROM
//                             `MAGPIE_ROM_CELL when `MAGPIE_ROM_IS_ROMCELL,
//                             else the SRAM cell held read-only
//   `MAGPIE_MACRO_PRELOAD   : (sim) INIT_HEX preloads SRAM macros through
//                             their preloadData task. ROM macros load their own
//                             <ROM_CELL>.rom.v content file from the run dir.
// Validated with the SRAM_BANK (8192x32) and ROM_4K (4096x32) macros; their
// real cell names are MEM_SRAM_CELL / MEM_ROM_CELL in tech/process.cfg.
// ---------------------------------------------------------------------------
`default_nettype none
module soc_mem_t28 #(
    parameter integer WORDS      = 32768,   // total 32-bit words (128 KB)
    parameter integer BANK_WORDS = 8192,    // words per bank = macro words
    parameter         READ_ONLY  = 0,
    parameter         INIT_HEX   = "",      // simulation preload (see above)
    parameter [1:0]   ROM_TSEL   = 2'b01    // ROM RTSEL/PTSEL/TRB (macro datasheet value)
) (
    input  wire        clk,
    input  wire        en,
    input  wire [31:0] addr,
    input  wire [3:0]  wstrb,
    input  wire [31:0] wdata,
    output wire [31:0] rdata,
    output wire        err
);
    localparam integer IW    = $clog2(WORDS);
    localparam integer BAW   = $clog2(BANK_WORDS);
    localparam integer NBANK = WORDS / BANK_WORDS;
    localparam integer BW    = (NBANK > 1) ? $clog2(NBANK) : 1;

    wire [IW-1:0]  idx      = addr[IW+1:2];
    wire [BAW-1:0] widx     = idx[BAW-1:0];
    wire [BW-1:0]  bank;
    generate if (NBANK > 1) begin : g_bsel
        assign bank = idx[IW-1:BAW];
    end else begin : g_bsel1
        assign bank = {BW{1'b0}};
    end endgenerate
    wire           is_write = en & (wstrb != 4'b0000);
    wire           is_read  = en & (wstrb == 4'b0000);
    wire           do_write = is_write & (READ_ONLY == 0);
    wire [31:0]    bweb     = ~{{8{wstrb[3]}}, {8{wstrb[2]}}, {8{wstrb[1]}}, {8{wstrb[0]}}};

    assign err = is_write & (READ_ONLY != 0);

    reg [BW-1:0] rbank_q;
    always @(posedge clk)
        if (is_read) rbank_q <= bank;

    wire [31:0] q [0:NBANK-1];
    assign rdata = q[(NBANK > 1) ? rbank_q : 0];

    genvar b;
    generate for (b = 0; b < NBANK; b = b + 1) begin : g_bank
        wire sel = (NBANK == 1) || (bank == b);
        wire ceb = ~(sel & (is_read | do_write));
        wire web = ~do_write;

        if (READ_ONLY != 0) begin : g_rom
`ifdef MAGPIE_T28_MACROS
  `ifdef MAGPIE_ROM_IS_ROMCELL
            `MAGPIE_ROM_CELL u_cell (
                .CLK(clk), .CEB(ceb), .A(widx), .SLP(1'b0),
                .RTSEL(ROM_TSEL), .PTSEL(ROM_TSEL), .TRB(ROM_TSEL), .Q(q[b]));
  `else
            `MAGPIE_SRAM_CELL u_cell (
                .CLK(clk), .CEB(ceb), .WEB(1'b1), .A(widx), .D(32'h0), .BWEB(32'hFFFF_FFFF),
                .AWT(1'b0), .SLP(1'b0), .SD(1'b0), .Q(q[b]));
  `endif
`else
            magpie_sprom_model #(.WORDS(BANK_WORDS), .AW(BAW)) u_cell (
                .CLK(clk), .CEB(ceb), .A(widx), .SLP(1'b0),
                .RTSEL(ROM_TSEL), .PTSEL(ROM_TSEL), .TRB(ROM_TSEL), .Q(q[b]));
  `ifndef SYNTHESIS
            reg [31:0] init_buf [0:WORDS-1];
            integer k;
            initial if (INIT_HEX != "") begin
                for (k = 0; k < WORDS; k = k + 1) init_buf[k] = 32'h0;
                $readmemh(INIT_HEX, init_buf);
                for (k = 0; k < BANK_WORDS; k = k + 1) u_cell.mem[k] = init_buf[b * BANK_WORDS + k];
            end
  `endif
`endif
        end else begin : g_ram
`ifdef MAGPIE_T28_MACROS
            `MAGPIE_SRAM_CELL u_cell (
`else
            magpie_spram_model #(.WORDS(BANK_WORDS), .AW(BAW)) u_cell (
`endif
                .CLK(clk), .CEB(ceb), .WEB(web), .A(widx), .D(wdata), .BWEB(bweb),
                .AWT(1'b0), .SLP(1'b0), .SD(1'b0), .Q(q[b]));
`ifndef SYNTHESIS
  `ifdef MAGPIE_T28_MACROS
    `ifdef MAGPIE_MACRO_PRELOAD
            // split INIT_HEX into one file per bank and use the macro's preloadData
            reg [31:0] init_buf [0:WORDS-1];
            reg [31:0] bank_buf [0:BANK_WORDS-1];
            reg [8*64-1:0] fname;
            integer k;
            initial if (INIT_HEX != "") begin
                for (k = 0; k < WORDS; k = k + 1) init_buf[k] = 32'h0;
                $readmemh(INIT_HEX, init_buf);
                for (k = 0; k < BANK_WORDS; k = k + 1) bank_buf[k] = init_buf[b * BANK_WORDS + k];
                $sformat(fname, "soc_mem_t28_%0d_bank%0d.hex", WORDS, b);
                $writememh(fname, bank_buf);
                #0.05 u_cell.preloadData(fname);   // after the macro's own time-0 init
            end
    `endif
  `else
            reg [31:0] init_buf [0:WORDS-1];
            integer k;
            initial if (INIT_HEX != "") begin
                for (k = 0; k < WORDS; k = k + 1) init_buf[k] = 32'h0;
                $readmemh(INIT_HEX, init_buf);
                for (k = 0; k < BANK_WORDS; k = k + 1) u_cell.mem[k] = init_buf[b * BANK_WORDS + k];
            end
  `endif
`endif
        end
    end endgenerate

    // synthesis translate_off
    initial begin
        if ((1 << IW) != WORDS || (1 << BAW) != BANK_WORDS || BANK_WORDS > WORDS)
            $fatal(1, "soc_mem_t28: WORDS and BANK_WORDS must be powers of two, BANK_WORDS <= WORDS");
    end
    // synthesis translate_on
endmodule
`default_nettype wire
