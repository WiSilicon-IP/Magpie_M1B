// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// P2a single-issue front end. The address generator presents one 8-byte block at a time.
// A command is accepted exactly when the memory grants it. Responses are
// ordered, at least one cycle later. Reset must also reset the response stream.
// The producer may cancel an ungranted command on flush. Granted reads drain.
// With REDIRECT_PUSH the redirect target can be accepted on the flush edge.
// A faulting younger instruction waits until it becomes the oldest.
module m1b_fetch64 #(parameter REDIRECT_PUSH = 0) (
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
    assign {pc,tail,predicted,slot,len32,target} = meta[head];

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

    always @(posedge clk) begin
        if (!resetn) begin
            alloc <= 0; fill <= 0; head <= 0;
            outstanding <= 0; available <= 0; stale <= 0;
        end else if (flush) begin
            alloc <= 0; fill <= 0; head <= 0;
            available <= 0;
            // Count a response on this edge once, even on repeated redirects.
            if (push) begin
                meta[0] <= {cmd_pc,cmd_tail,cmd_pred_taken,cmd_pred_slot,
                            cmd_pred_len32,cmd_pred_target};
                alloc <= 1;
            end
            outstanding <= outstanding - {2'b0,response} + {2'b0,push};
            stale <= outstanding - {2'b0,response};
        end else begin
            outstanding <= outstanding + {2'b0,push} - {2'b0,response};
            available <= available + {2'b0,write_data} - {2'b0,consume};
            if (response && stale != 0) stale <= stale - 1'b1;
            if (push) begin
                meta[alloc] <= {cmd_pc,cmd_tail,cmd_pred_taken,cmd_pred_slot,
                                cmd_pred_len32,cmd_pred_target};
                alloc <= alloc + 1'b1;
            end
            if (write_data) begin
                faults[fill] <= rerr;
                data[fill] <= {rerr[1] ? 32'b0 : rdata[63:32], rerr[0] ? 32'b0 : rdata[31:0]};
                fill <= fill + 1'b1;
            end
            if (consume) head <= head + 1'b1;
        end
    end
endmodule
