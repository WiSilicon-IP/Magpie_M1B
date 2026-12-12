// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// P2a single-issue front end. The address generator presents one 8-byte block at a time.
// A command is accepted exactly when the memory grants it. Responses are
// ordered, at least one cycle later. Reset must also reset the response stream.
// The producer may cancel an ungranted command on flush. Granted reads drain.
// With REDIRECT_PUSH the redirect target can be accepted on the flush edge.
// A faulting younger instruction waits until it becomes the oldest.
module m1b_fetch64 #(parameter REDIRECT_PUSH = 0, parameter integer IBUF_LATCH = 0,
                     parameter integer LATE_PRED = 0, parameter integer SPARSE_META = 0) (
    input clk, resetn, flush,
    input cmd_valid,
    output cmd_ready,
    input [31:1] cmd_pc,
    input cmd_tail, cmd_pred_taken,
    input [1:0] cmd_pred_slot,
    input cmd_pred_len32,
    input [31:0] cmd_pred_target,
    output req,
    output [31:0] addr,
    input gnt, rvalid,
    input [63:0] rdata,
    input [1:0] rerr,
    output err0, err_hi0, err1, idle,
    input [1:0] take_count,
    output [1:0] out_valid, out_bad_span,
    output [31:0] out_pc0, out_pc1, out_raw0, out_raw1,
    output [1:0] out_is16, out_pred_taken,
    output [31:0] out_pred_target0, out_pred_target1
);
    // Four credits cover returned blocks plus all outstanding reads,
    // including obsolete reads. Only current-path blocks occupy the ring.
    reg [67:0] meta [0:3];
    reg [63:0] data [0:3];
    reg [1:0] alloc, fill, head;
    reg [2:0] outstanding, stale, available;
    reg [1:0] faults [0:3];
    assign idle = outstanding == 0;
    // On a redirect only accepted old requests still consume credits.
    wire can_send = resetn && (flush ? (REDIRECT_PUSH != 0 && outstanding < 4)
                                       : (available + outstanding < 3'd4));
    assign req = can_send && cmd_valid;
    assign cmd_ready = can_send && gnt;
    assign addr = {cmd_pc[31:3],3'b000};
    wire push = req && gnt;
    wire response = rvalid && outstanding != 0;
    wire write_data = response && stale == 0 && !flush;
    wire consume;
    wire [31:1] pc;
    wire tail, predicted, len32;
    wire [1:0] slot;
    wire [31:0] target;
    // A non-taken prediction has no meaningful slot, length or target.
    // Mask the unwritten payload so it cannot leak stale data or X values.
    wire [34:0] payload;
    assign {pc,tail,predicted,payload} = meta[head];
    assign {slot,len32,target} = SPARSE_META != 0 && !predicted ? 35'd0 : payload;

    // Invalid words are replaced by a 16-bit placeholder on fill. A saved
    // residue therefore always starts in a good word. Offset 6 is a residue
    // only for a 32-bit instruction, whose last half is in the new low word.
    wire [1:0] fault = faults[head];
    wire crossing = out_pc0[2:1] == 3 && !out_is16[0];
    wire first_error = !crossing && fault[out_pc0[2]];
    assign err_hi0 = out_valid[0] && !first_error &&
        (crossing ? fault[0] : (out_pc0[2:1] == 1 && !out_is16[0] && fault[1]));
    // Lane 1 never spans blocks. If it faults, consume lane 0 only.
    assign err1 = out_valid[1] && (fault[out_pc1[2]] ||
                  (out_pc1[2:1] == 1 && !out_is16[1] && fault[1]));
    assign err0 = (out_valid[0] && first_error) || err_hi0;

    align2 #(.REDIRECT_PUSH(REDIRECT_PUSH)) alignment (
        .clk(clk), .resetn(resetn), .flush(flush),
        .block_valid(available != 0), .block_ready(consume),
        .block_pc(pc[31:3]), .block_start(pc[2:1]), .block_data(data[head]),
        .block_tail(tail), .block_pred_taken(predicted), .block_pred_slot(slot),
        .block_pred_len32(len32), .block_pred_target(target),
        .take_count(take_count), .out_valid(out_valid), .out_bad_span(out_bad_span),
        .out_pc0(out_pc0), .out_pc1(out_pc1), .out_raw0(out_raw0), .out_raw1(out_raw1),
        .out_is16(out_is16), .out_pred_taken(out_pred_taken),
        .out_pred_target0(out_pred_target0), .out_pred_target1(out_pred_target1)
    );

    // Redirect-push always allocates entry zero. Neither payload is read
    // architecturally until its corresponding credit has become available.
    wire [1:0] push_idx = flush ? 2'd0 : alloc;
    // Optional one-cycle prediction latency. The oldest possible response
    // fills data on the same edge as metadata, before available is raised.
    reg meta_pending;
    reg [1:0] saved_idx;
    reg [31:0] saved_cmd;
    always @(posedge clk) begin
        meta_pending <= resetn && push;
        if (push) begin
            saved_idx <= push_idx;
            saved_cmd <= {cmd_pc,cmd_tail};
        end
    end
    wire meta_write = LATE_PRED != 0 ? meta_pending && !flush : push;
    wire [1:0] meta_idx = LATE_PRED != 0 ? saved_idx : push_idx;
    wire [31:0] meta_cmd = LATE_PRED != 0 ? saved_cmd : {cmd_pc,cmd_tail};
    wire [67:0] meta_in = {meta_cmd,cmd_pred_taken,cmd_pred_slot,
                           cmd_pred_len32,cmd_pred_target};
    wire [63:0] data_in = {rerr[1] ? 32'd0 : rdata[63:32],
                           rerr[0] ? 32'd0 : rdata[31:0]};
    // Write PC and tail immediately. Only the row number crosses the
    // prediction stage. A row cannot be consumed before the first response.
    wire pred_write = meta_write && cmd_pred_taken;
    generate if (IBUF_LATCH == 0) begin : g_ff
        always @(posedge clk) begin
            if (SPARSE_META != 0) begin
                if (resetn && push) meta[push_idx][67:36] <= {cmd_pc,cmd_tail};
                if (resetn && meta_write) meta[meta_idx][35] <= cmd_pred_taken;
                if (resetn && pred_write) meta[meta_idx][34:0] <= meta_in[34:0];
            end else if (resetn && meta_write) meta[meta_idx] <= meta_in;
            if (resetn && write_data) data[fill] <= data_in;
        end
    end else begin : g_latch
`ifdef SYNTHESIS
`ifndef M1B_ICG_CELL
        M1B_LATCH_REQUIRES_TECHNOLOGY_ICG missing_icg();
`endif
`endif
        reg [67:0] meta_q;
        reg [63:0] data_q;
        always @(posedge clk) begin
            if (SPARSE_META != 0) begin
                if (push) meta_q[67:36] <= {cmd_pc,cmd_tail};
                if (pred_write) meta_q[34:0] <= meta_in[34:0];
            end else if (meta_write) meta_q <= meta_in;
            if (write_data) data_q <= data_in;
        end
        for (genvar j = 0; j < 4; j = j+1) begin : row
            wire mg, dg;
            wire meta_we = resetn && (SPARSE_META != 0 ? push && push_idx == j :
                                                        meta_write && meta_idx == j);
            wire data_we = resetn && write_data && fill == j;
`ifdef M1B_ICG_CELL
            `M1B_ICG_CELL cg_mg (.CP(clk), .E(meta_we), .TE(1'b0), .Q(mg));
`else
            // Event simulation only. Hold the gate enable stable while clk is high.
            reg en_mg;
            always @(*) if (!clk) en_mg <= meta_we;
            assign mg = clk && en_mg;
`endif
`ifdef M1B_ICG_CELL
            `M1B_ICG_CELL cg_dg (.CP(clk), .E(data_we), .TE(1'b0), .Q(dg));
`else
            // Event simulation only. Hold the gate enable stable while clk is high.
            reg en_dg;
            always @(*) if (!clk) en_dg <= data_we;
            assign dg = clk && en_dg;
`endif
            if (SPARSE_META != 0) begin : g_sparse
                wire pg;
                wire pred_we = resetn && pred_write && meta_idx == j;
`ifdef M1B_ICG_CELL
                `M1B_ICG_CELL cg_pg (.CP(clk), .E(pred_we), .TE(1'b0), .Q(pg));
`else
                reg en_pg;
                always @(*) if (!clk) en_pg <= pred_we;
                assign pg = clk && en_pg;
`endif
                // Keep the per-row taken bit in a FF. Consecutive grants can
                // write PC and prediction into different rows on one edge.
                always @(posedge clk)
                    if (resetn && meta_write && meta_idx == j) meta[j][35] <= cmd_pred_taken;
                always @(*) if (mg) meta[j][67:36] <= meta_q[67:36];
                always @(*) if (pg) meta[j][34:0] <= meta_q[34:0];
            end else begin : g_full
                always @(*) if (mg) meta[j] <= meta_q;
            end
            always @(*) if (dg) data[j] <= data_q;
        end
    end endgenerate

    always @(posedge clk) begin
        if (!resetn) begin
            alloc <= 0; fill <= 0; head <= 0;
            outstanding <= 0; available <= 0; stale <= 0;
        end else if (flush) begin
            alloc <= 0; fill <= 0; head <= 0;
            available <= 0;
            // Count a response on this edge once, even on repeated redirects.
            if (push) begin
                alloc <= 1;
            end
            outstanding <= outstanding - {2'b0,response} + {2'b0,push};
            stale <= outstanding - {2'b0,response};
        end else begin
            outstanding <= outstanding + {2'b0,push} - {2'b0,response};
            available <= available + {2'b0,write_data} - {2'b0,consume};
            if (response && stale != 0) stale <= stale - 1'b1;
            if (push) begin
                alloc <= alloc + 1'b1;
            end
            if (write_data) begin
                faults[fill] <= rerr;
                fill <= fill + 1'b1;
            end
            if (consume) head <= head + 1'b1;
        end
    end
endmodule
