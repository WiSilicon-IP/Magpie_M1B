// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// soc_mem_ecc -- SoC ROM / SRAM on the register bus with SEC-DED (39,32) ECC.
//   Same banking and bus contract as soc_mem_t28 (synchronous read, data one
//   cycle after the read pulse), extended with three handshake outputs for
//   axi4_to_reg:
//     busy  : a write is still in the pipeline; no new access may start
//     rhold : the read data is not valid yet (one extra cycle, errors only)
//     rerr  : the read data is wrong and could not be corrected
//
// Read  : cycle 0 access, cycle 1 raw data + syndrome. Clean word: data valid in
//         cycle 1 (no latency penalty). Non-zero syndrome: rhold=1 in cycle 1,
//         corrected data (or rerr) in cycle 2.
// Write : every write is registered first (cycle 0), then encoded and written
//         as a full 39-bit word (cycle 1). A write with partial byte strobes is
//         a read-modify-write: read (0), capture (1), correct + merge (2),
//         encode + write (3). busy covers the cycles after cycle 0.
//         A partial write onto an uncorrectable word is dropped and reported.
// The word address is folded into the check bits (see soc_secded_39_32.v).
//
// Memory must hold valid codewords before it is read or partially written:
// boot code clears the SRAM with full-word writes. The behavioural models are
// preloaded with valid codewords (INIT_HEX content, zero elsewhere).
//
// Cells: default magpie_spram_model / magpie_sprom_model with DW=39;
//   `MAGPIE_SRAM_ECC_CELL / `MAGPIE_ROM_ECC_CELL (39-bit macros, from tech/process.cfg) when defined;
//   with `MAGPIE_T28_MACROS but no ECC cell names, MEM_ECC=1 elaboration stops with $error (39-bit
//   compiler macros; SRAM needs no bit-write mask, BWEB is tied low).
// ---------------------------------------------------------------------------
`default_nettype none
module soc_mem_ecc #(
    parameter integer WORDS      = 32768,
    parameter integer BANK_WORDS = 8192,
    parameter         READ_ONLY  = 0,
    parameter         INIT_HEX   = "",
    parameter [1:0]   ROM_TSEL   = 2'b01,
    // R2 background scrubber (0 = not built). When built and scrub_en_i = 1, one word is
    // read in an idle cycle every 2^(scrub_exp_i+4) clocks; a single-bit error is
    // corrected and written back (RAM) or only reported (ROM), an uncorrectable word is
    // reported. Functional accesses always have priority; a write-back holds busy for
    // one cycle. A write-back is dropped (and the word re-read later) if the word was
    // written functionally in between.
    parameter         SCRUB      = 0
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,
    input  wire [31:0] addr,
    input  wire [3:0]  wstrb,
    input  wire [31:0] wdata,
    output wire [31:0] rdata,
    output wire        err,        // write to a read-only memory (write cycle)
    output wire        busy,
    output wire        rhold,
    output wire        rerr,
    // error reporting (one-cycle pulses) and injection
    input  wire [1:0]  inject_i,   // 01: flip one bit, 10: flip two bits of the next written word
    output reg         ecc_ce_o,   // single-bit error corrected
    output reg         ecc_ue_o,   // uncorrectable error
    output reg  [31:0] ecc_addr_o, // byte offset of the last reported error
    // scrubber control / status (tie scrub_en_i = 0 when unused)
    input  wire        scrub_en_i,
    input  wire [3:0]  scrub_exp_i,
    output reg         scrub_pass_o // one-cycle pulse: the scrubber wrapped around
);
    localparam integer IW    = $clog2(WORDS);
    localparam integer BAW   = $clog2(BANK_WORDS);
    localparam integer NBANK = WORDS / BANK_WORDS;
    localparam integer BW    = (NBANK > 1) ? $clog2(NBANK) : 1;

    localparam [2:0] W_IDLE = 3'd0, W_ENC = 3'd1, W_RMW1 = 3'd2, W_RMW2 = 3'd3;

    reg  [2:0]    wstate;
    reg  [IW-1:0] w_idx_q;
    reg  [31:0]   w_data_q;
    reg  [3:0]    w_strb_q;

    wire [IW-1:0] idx      = addr[IW+1:2];
    wire          idle     = (wstate == W_IDLE);
    wire          acc      = en & idle;
    wire          is_write = acc & (wstrb != 4'b0000);
    wire          is_read  = acc & (wstrb == 4'b0000);
    wire          wr_ok    = is_write & (READ_ONLY == 0);
    wire          wr_full  = wr_ok & (wstrb == 4'b1111);
    wire          wr_part  = wr_ok & (wstrb != 4'b1111);

    assign err  = en & (wstrb != 4'b0000) & (READ_ONLY != 0);
    assign busy = ~idle;

    // ------------------------------------------------------------ memory port
    // scrubber state (constant 0 when SCRUB = 0)
    reg  [IW-1:0] s_idx_q;
    reg  [19:0]   s_tmr_q;
    reg           s_due_q, s_rd_q, s_chk_q, s_wb_q, s_stale_q;
    reg  [31:0]   s_data_q;
    reg  [6:0]    s_syn_q;
    reg           rd_pend, fix_pend;
    wire          scrub_on = (SCRUB != 0) & scrub_en_i;
    wire          s_slot   = idle & ~en & ~rd_pend & ~fix_pend;          // memory port is free
    wire          s_rd     = scrub_on & s_due_q & ~s_rd_q & ~s_chk_q & ~s_wb_q & s_slot;
    wire          s_wb_go  = (SCRUB != 0) & s_wb_q & idle & ~en;

    wire          mem_rd   = is_read | wr_part | s_rd;     // cycle-0 read (also RMW / scrub read)
    wire          mem_wr   = (wstate == W_ENC);
    wire [IW-1:0] rd_idx   = s_rd ? s_idx_q : idx;
    wire [IW-1:0] mem_idx  = mem_wr ? w_idx_q : rd_idx;
    wire [BAW-1:0] mem_a   = mem_idx[BAW-1:0];
    wire [BW-1:0] mem_bank;
    generate if (NBANK > 1) begin : g_bsel
        assign mem_bank = mem_idx[IW-1:BAW];
    end else begin : g_bsel1
        assign mem_bank = {BW{1'b0}};
    end endgenerate

    function [14:0] ecc_addr15(input [IW-1:0] i);
        ecc_addr15 = i;   // zero-extended to 15 bits
    endfunction

    wire [6:0]  w_check;
    soc_secded_enc u_enc (.data_i(w_data_q), .addr_i(ecc_addr15(w_idx_q)), .check_o(w_check));
    wire [38:0] mem_d = {w_check, w_data_q} ^ {37'd0, inject_i[1], inject_i[1] | inject_i[0]};

    reg [BW-1:0]  rbank_q;
    reg [IW-1:0]  r_idx_q;
    reg           rmw_pend;
    wire [38:0]   q [0:NBANK-1];
    wire [38:0]   q_sel = q[(NBANK > 1) ? rbank_q : 0];

    // ---------------------------------------------------------- read checking
    wire [6:0] syn;
    soc_secded_syn u_syn (.code_i(q_sel), .addr_i(ecc_addr15(r_idx_q)), .syn_o(syn));
    wire       syn_nz = (syn != 7'h00);

    reg  [31:0] fix_data_q;
    reg  [6:0]  fix_syn_q;
    // fix_pend: cycle 2 of a read with a non-zero syndrome
    wire [31:0] fixed;
    wire        fix_single, fix_uncorr;
    soc_secded_fix u_fix (.data_i(fix_data_q), .syn_i(fix_syn_q), .data_o(fixed),
                          .single_o(fix_single), .uncorr_o(fix_uncorr));

    assign rhold = rd_pend & syn_nz;
    assign rdata = fix_pend ? fixed : q_sel[31:0];
    assign rerr  = fix_pend & fix_uncorr;

    wire [31:0] s_fixed;
    wire        s_single, s_uncorr;
    generate if (SCRUB != 0) begin : g_sfix
        soc_secded_fix u_sfix (.data_i(s_data_q), .syn_i(s_syn_q), .data_o(s_fixed),
                               .single_o(s_single), .uncorr_o(s_uncorr));
    end else begin : g_nosfix
        assign s_fixed = 32'h0; assign s_single = 1'b0; assign s_uncorr = 1'b0;
    end endgenerate
    wire        s_tmr_hit  = s_tmr_q[{1'b0, scrub_exp_i} + 5'd4];
    wire        s_decide   = s_chk_q & ~fix_pend & (wstate != W_RMW2);   // never collide with a functional report
    wire        s_advance  = (s_decide & ((s_syn_q == 7'h00) | s_uncorr | (READ_ONLY != 0) )) |
                             (s_wb_go & ~wr_ok & ~s_stale_q);

    wire [31:0] merged = { w_strb_q[3] ? w_data_q[31:24] : fixed[31:24],
                           w_strb_q[2] ? w_data_q[23:16] : fixed[23:16],
                           w_strb_q[1] ? w_data_q[15: 8] : fixed[15: 8],
                           w_strb_q[0] ? w_data_q[ 7: 0] : fixed[ 7: 0] };

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wstate <= W_IDLE; w_idx_q <= {IW{1'b0}}; w_data_q <= 32'h0; w_strb_q <= 4'h0;
            rbank_q <= {BW{1'b0}}; r_idx_q <= {IW{1'b0}}; rd_pend <= 1'b0; rmw_pend <= 1'b0;
            fix_data_q <= 32'h0; fix_syn_q <= 7'h0; fix_pend <= 1'b0;
            ecc_ce_o <= 1'b0; ecc_ue_o <= 1'b0; ecc_addr_o <= 32'h0;
            s_idx_q <= {IW{1'b0}}; s_tmr_q <= 20'h0; s_due_q <= 1'b0; s_rd_q <= 1'b0; s_chk_q <= 1'b0;
            s_wb_q <= 1'b0; s_stale_q <= 1'b0; s_data_q <= 32'h0; s_syn_q <= 7'h0; scrub_pass_o <= 1'b0;
        end else begin
            ecc_ce_o <= 1'b0;
            ecc_ue_o <= 1'b0;
            rd_pend  <= is_read;
            fix_pend <= rd_pend & syn_nz;
            if (mem_rd) begin
                rbank_q <= mem_bank;
                r_idx_q <= rd_idx;
            end
            // ---------------------------------------------------- scrubber (R2)
            scrub_pass_o <= 1'b0;
            if (SCRUB != 0) begin
                if (!scrub_on) begin
                    s_tmr_q <= 20'h0; s_due_q <= 1'b0;
                end else if (!s_due_q) begin
                    if (s_tmr_hit) begin s_tmr_q <= 20'h0; s_due_q <= 1'b1; end
                    else           s_tmr_q <= s_tmr_q + 20'd1;
                end
                s_rd_q <= s_rd;
                if (s_rd) s_stale_q <= 1'b0;
                else if (wr_ok && (idx == s_idx_q)) s_stale_q <= 1'b1;     // word rewritten meanwhile
                if (s_rd_q) begin
                    s_data_q <= q_sel[31:0];
                    s_syn_q  <= syn;
                    s_chk_q  <= 1'b1;
                end
                if (s_decide) begin
                    s_chk_q <= 1'b0;
                    if (s_syn_q != 7'h00) begin
                        ecc_ce_o   <= s_single;
                        ecc_ue_o   <= s_uncorr;
                        ecc_addr_o <= {{(30-IW){1'b0}}, s_idx_q, 2'b00};
                        if (s_single && (READ_ONLY == 0)) s_wb_q <= 1'b1;
                    end
                end
                if (s_wb_go && !wr_ok) s_wb_q <= 1'b0;     // written back, or dropped when stale
                if (s_advance) begin
                    s_due_q <= 1'b0;
                    s_idx_q <= s_idx_q + 1'b1;
                    if (&s_idx_q) scrub_pass_o <= 1'b1;
                end else if (s_wb_go && !wr_ok && s_stale_q) begin
                    s_due_q <= 1'b0;                        // re-read the same word next interval
                end
            end
            if (rd_pend | (wstate == W_RMW1)) begin
                fix_data_q <= q_sel[31:0];
                fix_syn_q  <= syn;
            end
            // report a read error in its fix cycle
            if (fix_pend) begin
                ecc_ce_o   <= fix_single;
                ecc_ue_o   <= fix_uncorr;
                ecc_addr_o <= {{(30-IW){1'b0}}, r_idx_q, 2'b00};
            end
            case (wstate)
                W_IDLE: if (wr_ok) begin
                    w_idx_q  <= idx;
                    w_data_q <= wdata;
                    w_strb_q <= wstrb;
                    wstate   <= wr_full ? W_ENC : W_RMW1;
                end else if (s_wb_go && !s_stale_q) begin     // scrubber write-back of a corrected word
                    w_idx_q  <= s_idx_q;
                    w_data_q <= s_fixed;
                    w_strb_q <= 4'hF;
                    wstate   <= W_ENC;
                end
                W_RMW1: wstate <= W_RMW2;             // memory output captured into fix_*_q
                W_RMW2: begin                         // correct + merge
                    w_data_q <= merged;
                    if (fix_syn_q != 7'h00) begin
                        ecc_ce_o   <= fix_single;
                        ecc_ue_o   <= fix_uncorr;
                        ecc_addr_o <= {{(30-IW){1'b0}}, w_idx_q, 2'b00};
                    end
                    wstate <= fix_uncorr ? W_IDLE : W_ENC;   // never bless a corrupted word
                end
                W_ENC:  wstate <= W_IDLE;             // encode + write this cycle
                default: wstate <= W_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------ banks
    genvar b;
    generate for (b = 0; b < NBANK; b = b + 1) begin : g_bank
        wire sel = (NBANK == 1) || (mem_bank == b);
        wire ceb = ~(sel & (mem_rd | mem_wr));
        wire web = ~mem_wr;

        if (READ_ONLY != 0) begin : g_rom
`ifdef MAGPIE_ROM_ECC_CELL
            `MAGPIE_ROM_ECC_CELL u_cell (
                .CLK(clk), .CEB(ceb), .A(mem_a), .SLP(1'b0),
                .RTSEL(ROM_TSEL), .PTSEL(ROM_TSEL), .TRB(ROM_TSEL), .Q(q[b]));
`elsif MAGPIE_T28_MACROS
            // Only reached when MEM_ECC=1 elaborates this module (soc_mem_ecc is not
            // instantiated for MEM_ECC=0): refuse to fall back to a behavioural ROM.
            $error("soc_mem_ecc: MEM_ECC=1 with MAGPIE_T28_MACROS requires MAGPIE_ROM_ECC_CELL (39-bit ROM macro)");
`else
            magpie_sprom_model #(.WORDS(BANK_WORDS), .AW(BAW), .DW(39)) u_cell (
                .CLK(clk), .CEB(ceb), .A(mem_a), .SLP(1'b0),
                .RTSEL(ROM_TSEL), .PTSEL(ROM_TSEL), .TRB(ROM_TSEL), .Q(q[b]));
`endif
        end else begin : g_ram
`ifdef MAGPIE_SRAM_ECC_CELL
            `MAGPIE_SRAM_ECC_CELL u_cell (
                .CLK(clk), .CEB(ceb), .WEB(web), .A(mem_a), .D(mem_d), .BWEB(39'h0),
                .AWT(1'b0), .SLP(1'b0), .SD(1'b0), .Q(q[b]));
`elsif MAGPIE_T28_MACROS
            $error("soc_mem_ecc: MEM_ECC=1 with MAGPIE_T28_MACROS requires MAGPIE_SRAM_ECC_CELL (39-bit SRAM macro)");
`else
            magpie_spram_model #(.WORDS(BANK_WORDS), .AW(BAW), .DW(39)) u_cell (
                .CLK(clk), .CEB(ceb), .WEB(web), .A(mem_a), .D(mem_d), .BWEB(39'h0),
                .AWT(1'b0), .SLP(1'b0), .SD(1'b0), .Q(q[b]));
`endif
        end

`ifndef SYNTHESIS
  `ifndef MAGPIE_T28_MACROS
        // Simulation preload with valid codewords: INIT_HEX content, zero elsewhere
        // (stands for the boot-time SRAM clear / the ROM image with check bits).
        // +ecc_no_preload leaves the SRAM models uninitialised.
        reg [31:0] init_buf [0:WORDS-1];
        reg [38:0] code_buf [0:BANK_WORDS-1];
        reg        code_valid = 1'b0;
        integer k;
        reg [IW-1:0] wi;
        reg [31:0]   wd;
        wire [6:0]   wc;
        soc_secded_enc u_init_enc (.data_i(wd), .addr_i(ecc_addr15(wi)), .check_o(wc));
        initial if ((READ_ONLY != 0) || !$test$plusargs("ecc_no_preload")) begin
            for (k = 0; k < WORDS; k = k + 1) init_buf[k] = 32'h0;
            if (INIT_HEX != "") $readmemh(INIT_HEX, init_buf);
            for (k = 0; k < BANK_WORDS; k = k + 1) begin
                wi = b * BANK_WORDS + k;
                wd = init_buf[b * BANK_WORDS + k];
                #0 code_buf[k] = {wc, wd};
            end
            code_valid = 1'b1;
        end
        if (READ_ONLY != 0) begin : g_rom_init
            always @(posedge code_valid) for (k = 0; k < BANK_WORDS; k = k + 1) g_rom.u_cell.mem[k] = code_buf[k];
        end else begin : g_ram_init
            always @(posedge code_valid) for (k = 0; k < BANK_WORDS; k = k + 1) g_ram.u_cell.mem[k] = code_buf[k];
        end
  `endif
`endif
    end endgenerate

    // synthesis translate_off
    initial begin
        if ((1 << IW) != WORDS || (1 << BAW) != BANK_WORDS || BANK_WORDS > WORDS || IW > 15)
            $fatal(1, "soc_mem_ecc: WORDS/BANK_WORDS must be powers of two, BANK_WORDS <= WORDS <= 32768");
    end
    // synthesis translate_on
endmodule
`default_nettype wire
