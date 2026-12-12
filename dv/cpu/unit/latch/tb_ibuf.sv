// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Exercise the two implementations with identical grants, responses and redirects.
module tb_ibuf;
    bit clk, resetn, flush, cmd_valid, cmd_tail, cmd_pred_taken, cmd_pred_len32;
    bit [31:1] cmd_pc;
    bit [1:0] cmd_pred_slot, rerr, take_count;
    bit [31:0] cmd_pred_target;
    bit [63:0] rdata;
    bit gnt, rvalid;
    wire [1:0] valid[2], bad[2];
    wire req[2], ready[2], idle[2];
    int pending, redirects, simultaneous, dropped;
    always #5 clk = !clk;
    for (genvar i=0; i<2; i++) begin : impl
        m1b_fetch64 #(.REDIRECT_PUSH(1), .IBUF_LATCH(i)) q (
            .clk(clk), .resetn(resetn), .flush(flush),
            .cmd_valid(cmd_valid), .cmd_ready(ready[i]), .cmd_pc(cmd_pc),
            .cmd_tail(cmd_tail), .cmd_pred_taken(cmd_pred_taken),
            .cmd_pred_slot(cmd_pred_slot), .cmd_pred_len32(cmd_pred_len32),
            .cmd_pred_target(cmd_pred_target), .req(req[i]), .addr(),
            .gnt(gnt), .rvalid(rvalid), .rdata(rdata), .rerr(rerr),
            .take_count(take_count), .out_valid(valid[i]), .out_bad_span(bad[i]),
            .out_pc0(), .out_pc1(), .out_raw0(), .out_raw1(), .out_is16(),
            .out_pred_taken(), .out_pred_target0(), .out_pred_target1(),
            .err0(), .err_hi0(), .err1(), .idle(idle[i]));
    end
    initial begin
        repeat (3) @(negedge clk);
        repeat (20000) begin
            resetn = $urandom_range(399) != 0;
            flush = $urandom_range(7) == 0;
            if (!resetn) pending = 0;
            cmd_valid = resetn && $urandom_range(4) != 0;
            cmd_pc = $urandom;
            cmd_tail = 0;
            cmd_pred_taken = $urandom_range(3) == 0;
            cmd_pred_slot = $urandom;
            cmd_pred_len32 = $urandom;
            cmd_pred_target = $urandom;
            gnt = $urandom_range(3) != 0;
            rvalid = pending > 0 && $urandom_range(2) != 0;
            rdata = {$urandom,$urandom};
            rerr = $urandom_range(15) == 0 ? 2'b01 : 2'b00;
            #1;
            take_count = flush || !valid[0][0] ? 0 : $urandom_range(valid[0][1] ? 2 : 1);
            @(posedge clk);
            if (req[0] && gnt) pending++;
            if (rvalid) pending--;
            if (pending < 0 || pending > 4) $fatal(1,"bad credit count");
            if (flush && req[0] && gnt) redirects++;
            if (impl[0].q.push && impl[0].q.write_data) simultaneous++;
            if (rvalid && impl[0].q.stale != 0) dropped++;
            // Change payload while the selected latch is transparent.
            #1;
            rdata = ~rdata;
            cmd_pred_target = ~cmd_pred_target;
            #2;
            if ({valid[0],bad[0],ready[0],req[0],idle[0]} !==
                {valid[1],bad[1],ready[1],req[1],idle[1]}) $fatal(1,"control");
            for (int j=0;j<4;j++) begin
                if (impl[0].q.data[j] !== impl[1].q.data[j]) $fatal(1,"data row %d",j);
                if (impl[0].q.meta[j] !== impl[1].q.meta[j]) $fatal(1,"meta row %d",j);
            end
            @(negedge clk);
        end
        if (!redirects || !simultaneous || !dropped) $fatal(1,"coverage");
        $display("PASS IBUF 20000 cycles redirect_push=%0d push_fill=%0d stale=%0d",
                 redirects,simultaneous,dropped);
        $finish;
    end
endmodule
