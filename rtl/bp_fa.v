// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// bp_fa.v — fetch-address branch target buffer (decoupled fetch, FETCH_DECOUPLED=1)
// -----------------------------------------------------------------------------
// Looked up with the fetch WORD address (the address register of fetch.v), so a
// correctly predicted taken branch costs no bubble: the next fetch address is the
// target. One entry per word: a word holds up to two RVC instructions; the entry
// records which half the branch starts in (slot = PC[1]) and whether it is a 32-bit
// instruction (len32). A 32-bit branch starting in slot 1 crosses into the next word
// ("span"): fetch then reads that word too before going to the target.
//
// Entry: { valid, tag, slot, len32, target[31:1], counter[1:0] }; direct mapped.
// Read (combinational): hit -> predict taken when counter[1] = 1.
// Write (synchronous, registered MEM-stage update, same port as bp.v plus len32):
//   same word and same slot -> counter saturates up / down, target / len32 rewritten
//   otherwise (miss or other slot of the word) -> allocate only on a taken update
// The prediction is a hint: every prediction is checked in EX/MEM (ERRATA-0028), so
// a stale or partial-tag entry only costs a misprediction.
// =============================================================================

`include "def.vh"

module bp_fa #(
    parameter integer ENTRIES  = 16,
    parameter integer TAG_BITS = 0      // 0 or >= full width = full tag
) (
    input             clk,
    input             resetn,

    // ---- Read port (combinational, fetch word address) ----
    input      [31:2] rd_word,
    output            rd_taken,
    output            rd_slot,
    output            rd_len32,
    output     [31:1] rd_target,

    // ---- Write port (synchronous, BP update from MEM stage) ----
    input             upd_valid,
    input      [31:1] upd_pc,
    input             upd_len32,
    input             upd_taken,
    input      [31:1] upd_target
);

    localparam integer IDX_BITS = $clog2(ENTRIES);
    localparam integer TAG_LSB  = 2 + IDX_BITS;
    localparam integer FULL_TAG = 32 - TAG_LSB;
    localparam integer TW       = (TAG_BITS <= 0 || TAG_BITS > FULL_TAG) ? FULL_TAG : TAG_BITS;

    reg           valid  [0:ENTRIES-1];
    reg [TW-1:0]  tag    [0:ENTRIES-1];
    reg           slot   [0:ENTRIES-1];
    reg           len32  [0:ENTRIES-1];
    reg [31:1]    target [0:ENTRIES-1];
    reg [1:0]     cnt    [0:ENTRIES-1];

    // Fold higher PC bits into the word index to reduce conflicts between
    // nearby loops. The full tag still distinguishes every colliding word.
    function automatic [IDX_BITS-1:0] index_of(input [31:2] word_pc);
        index_of = word_pc[2 +: IDX_BITS] ^ word_pc[8 +: IDX_BITS];
    endfunction
    wire [IDX_BITS-1:0] rd_idx = index_of(rd_word);
    wire [TW-1:0]       rd_tag = rd_word[TAG_LSB +: TW];
    wire                rd_hit = valid[rd_idx] && (tag[rd_idx] == rd_tag);

`ifdef BP_CHAOS
    // Simulation-only prediction fault model (same intent as bp.v): about one lookup
    // in BP_CHAOS predicts "taken" to an arbitrary nearby target from a random slot.
    reg        chaos_hit, chaos_slot, chaos_len;
    reg [31:0] chaos_off, chaos_rnd;
    initial begin chaos_hit = 1'b0; chaos_slot = 1'b0; chaos_len = 1'b0; chaos_off = 32'h0; end
    always @(negedge clk) begin
        chaos_rnd   = $urandom;
        chaos_hit  <= resetn && ((chaos_rnd[15:0] % `BP_CHAOS) == 0);
        chaos_slot <= chaos_rnd[24];
        chaos_len  <= chaos_rnd[25];
        chaos_off  <= {{24{chaos_rnd[23]}}, chaos_rnd[23:17], 1'b0};
    end
    wire [31:0] chaos_tgt = {rd_word, 2'b00} + chaos_off;
    assign rd_taken  = chaos_hit | (rd_hit && cnt[rd_idx][1]);
    assign rd_slot   = chaos_hit ? chaos_slot : slot[rd_idx];
    assign rd_len32  = chaos_hit ? chaos_len  : len32[rd_idx];
    assign rd_target = chaos_hit ? chaos_tgt[31:1] : target[rd_idx];
`else
    assign rd_taken  = rd_hit && cnt[rd_idx][1];
    assign rd_slot   = slot[rd_idx];
    assign rd_len32  = len32[rd_idx];
    assign rd_target = target[rd_idx];
`endif

    wire [IDX_BITS-1:0] wr_idx = index_of(upd_pc[31:2]);
    wire [TW-1:0]       wr_tag = upd_pc[TAG_LSB +: TW];
    wire                wr_hit = valid[wr_idx] && (tag[wr_idx] == wr_tag) && (slot[wr_idx] == upd_pc[1]);
    wire                wr_en  = upd_valid && (wr_hit || upd_taken);
    wire [1:0]          cur    = cnt[wr_idx];
    wire [1:0]          nxt    = wr_hit ? (upd_taken ? ((cur == 2'b11) ? 2'b11 : cur + 2'd1)
                                                     : ((cur == 2'b00) ? 2'b00 : cur - 2'd1))
                                        : 2'b10;   // newly allocated by a taken update: weakly taken

    integer i;
    always @(posedge clk) begin
        if (!resetn) begin
            for (i = 0; i < ENTRIES; i = i + 1) begin
                valid[i]  <= 1'b0;
                tag[i]    <= {TW{1'b0}};
                slot[i]   <= 1'b0;
                len32[i]  <= 1'b0;
                target[i] <= 31'h0;
                cnt[i]    <= 2'b01;
            end
        end else if (wr_en) begin
            valid[wr_idx]  <= 1'b1;
            tag[wr_idx]    <= wr_tag;
            slot[wr_idx]   <= upd_pc[1];
            len32[wr_idx]  <= upd_len32;
            cnt[wr_idx]    <= nxt;
            if (upd_taken) target[wr_idx] <= upd_target;
        end
    end

`ifndef SYNTHESIS
    initial begin
        if (ENTRIES < 2 || (ENTRIES & (ENTRIES - 1)) != 0) begin
            $display("bp_fa: ENTRIES must be a power of two >= 2"); $finish;
        end
    end
`endif

endmodule
