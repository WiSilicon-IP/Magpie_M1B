// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
//
// Hold the fetch queue head (all block_* inputs) until valid && ready at a
// rising edge. block_pc is 8-byte aligned; block_start selects its first
// on-path halfword (usually zero, or the redirect/branch target offset).
// Slot 0 occupies block_data[15:0]. A prediction belongs to the instruction
// covering block_pred_slot. block_pred_len32 describes the BTB prediction.
// A predicted crossing requires a following block_tail entry at base + 8.
// A tail entry supplies only slot 0; its prediction and start are ignored.
// Nonpredicted crossings use a sequential entry with block_start == 0.
//
// out_valid and out_bad_span are indexed by lane (0 is oldest). take_count
// accepts a prefix of up to two valid instructions, clamped to availability.
// out_bad_span marks a non-consumable lane, with its PC for prediction-disabled
// refetch; accept any older lane before acting on the fault. A stalled queue
// head stays in place, including when a fault is oldest. flush (redirect)
// cancels input/output handshakes and clears both the cursor and saved residue.
// The producer discards wrong-path entries and supplies the new block_start.
// Default mode requires registered redirects when driven from these outputs.
// Integrated mode keeps pre-edge outputs visible so a return can itself
// redirect fetch. The flush still resets all state at the edge.
module align2 #(parameter REDIRECT_PUSH = 0) (
    input             clk,
    input             resetn,
    input             flush,
    input             block_valid,
    output            block_ready,
    input      [31:3] block_pc,
    input      [63:0] block_data,
    input      [1:0]  block_start,
    input             block_tail,
    input             block_pred_taken,
    input      [1:0]  block_pred_slot,
    input             block_pred_len32,
    input      [31:0] block_pred_target,
    input      [1:0]  take_count,
    output     [1:0]  out_valid,
    output     [1:0]  out_bad_span,
    output     [31:0] out_pc0,
    output     [31:0] out_pc1,
    output     [31:0] out_raw0,
    output     [31:0] out_raw1,
    output     [1:0]  out_is16,
    output     [1:0]  out_pred_taken,
    output     [31:0] out_pred_target0,
    output     [31:0] out_pred_target1
);
    localparam [2:0] END_BLOCK = 3'd4;

    reg        partial;
    reg [1:0]  cursor;
    reg        residue_valid;
    reg [15:0] residue_half;
    reg [28:0] residue_base;
    reg        residue_taken;
    reg [31:0] residue_target;

    wire [31:0] raw [0:3];
    wire [3:0] is16, predicted, spans, bad;
    wire [2:0] successor [0:3];

    genvar slot;
    generate for (slot = 0; slot < 4; slot = slot + 1) begin : candidates
        localparam [2:0] HERE = slot;
        wire [15:0] low_half = block_data[16*slot +: 16];
        wire [15:0] high_half;
        if (slot == 3) begin : last_slot
            assign high_half = 16'b0;
        end else begin : inner_slot
            assign high_half = block_data[16*(slot+1) +: 16];
        end
        assign is16[slot] = low_half[1:0] != 2'b11;
        assign raw[slot] = {is16[slot] ? 16'b0 : high_half, low_half};
        assign predicted[slot] = block_pred_taken &&
            ((block_pred_slot == HERE[1:0]) ||
             (slot < 3 && !is16[slot] && block_pred_slot == (HERE[1:0] + 2'd1)));
        assign spans[slot] = slot == 3 && !is16[slot];
        assign bad[slot] = spans[slot] && predicted[slot] && !block_pred_len32;
        assign successor[slot] = (predicted[slot] || slot == 3) ? END_BLOCK :
                                 HERE + (is16[slot] ? 3'd1 : 3'd2);
    end endgenerate

    wire active = resetn && (!flush || REDIRECT_PUSH != 0) && block_valid;
    wire [1:0] first = partial ? cursor : block_start;
    wire residue_bad = (block_pc != residue_base + 29'd1) ||
                       (block_tail != residue_taken) ||
                       (!block_tail && block_start != 2'd0);
    wire residue_pred = residue_taken ||
                        (!block_tail && block_pred_taken && block_pred_slot == 2'd0);
    wire [2:0] after0 = residue_valid ? (residue_pred ? END_BLOCK : 3'd1) :
                                       successor[first];
    wire [1:0] second = after0[1:0];
    wire after0_in_block = after0 < END_BLOCK;

    assign out_bad_span[0] = active &&
        (residue_valid ? residue_bad : !block_tail && bad[first]);
    assign out_valid[0] = active &&
        (residue_valid ? !residue_bad : !block_tail && !spans[first]);
    assign out_bad_span[1] = out_valid[0] && after0_in_block && bad[second];
    assign out_valid[1] = out_valid[0] && after0_in_block && !spans[second];

    assign out_pc0 = residue_valid ? {residue_base, 3'b110} : {block_pc, first, 1'b0};
    assign out_pc1 = {block_pc, second, 1'b0};
    assign out_raw0 = residue_valid ? {block_data[15:0], residue_half} : raw[first];
    assign out_raw1 = raw[second];
    assign out_is16 = {is16[second], !residue_valid && is16[first]};
    assign out_pred_taken = {out_valid[1] && predicted[second],
                             out_valid[0] && (residue_valid ? residue_pred : predicted[first])};
    assign out_pred_target0 = residue_valid && residue_taken ? residue_target : block_pred_target;
    assign out_pred_target1 = block_pred_target;

    wire take0 = out_valid[0] && take_count != 2'd0;
    wire take1 = out_valid[1] && take_count >= 2'd2;
    wire [2:0] next_slot = take1 ? successor[second] : take0 ? after0 : {1'b0, first};
    // Capture the first half only after all older instructions have been accepted.
    // This also permits capture when the second take advances past lane 1.
    wire save_residue = active && !block_tail && (!residue_valid || take0) &&
                        next_slot == 3'd3 && spans[3] && !bad[3];
    wire done = take0 && next_slot == END_BLOCK;
    wire unused_tail = active && block_tail && !residue_valid;
    assign block_ready = done || save_residue || unused_tail;

    always @(posedge clk) begin
        if (!resetn || flush) begin
            partial        <= 1'b0;
            cursor         <= 2'd0;
            residue_valid  <= 1'b0;
            residue_half   <= 16'd0;
            residue_base   <= 29'd0;
            residue_taken  <= 1'b0;
            residue_target <= 32'd0;
        end else begin
            if (block_ready)
                partial <= 1'b0;
            else if (take0) begin
                partial <= 1'b1;
                cursor  <= next_slot[1:0];
            end
            // A new spanning halfword replaces the one consumed this cycle.
            if (save_residue) begin
                residue_valid  <= 1'b1;
                residue_half   <= block_data[63:48];
                residue_base   <= block_pc;
                residue_taken  <= predicted[3];
                residue_target <= block_pred_target;
            end else if (take0) begin
                residue_valid <= 1'b0;
            end
        end
    end
endmodule
