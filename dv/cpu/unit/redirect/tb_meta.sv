// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Compare immediate and one-cycle prediction delivery at the queue output.
// The same issued block must carry the same metadata through flush and wrap.
module tb_meta #(parameter integer LATCH=0, SPARSE=0, LATE=1);
    bit clk, resetn, flush, issue, grant, response, tail;
    bit [31:1] pc;
    bit [35:0] hint, delayed;
    bit [63:0] data;
    bit [1:0] err, consume;
    wire req[2], ready[2], idle[2], e0[2], hi[2], e1[2];
    wire [1:0] valid[2], bad[2], short_op[2], pred[2];
    wire [31:0] pc0[2],pc1[2],raw0[2],raw1[2],target0[2],target1[2];
    integer count, redirects, repeated, dual, taken, stale, first, simultaneous;
    bit last_flush;
    integer writes=0, payload_writes=0;
    always #5 clk=!clk;
    for (genvar k=0;k<2;k++) begin : impl
        wire [35:0] p = k==0 || !LATE ? hint : delayed;
        m1b_fetch64 #(.REDIRECT_PUSH(1),.IBUF_LATCH(LATCH),.LATE_PRED(k && LATE),.SPARSE_META(k && SPARSE)) q(
            .clk(clk),.resetn(resetn),.flush(flush),.cmd_valid(issue),
            .cmd_ready(ready[k]),.cmd_pc(pc),.cmd_tail(tail),
            .cmd_pred_taken(p[35]),.cmd_pred_slot(p[34:33]),
            .cmd_pred_len32(p[32]),.cmd_pred_target(p[31:0]),
            .req(req[k]),.addr(),.gnt(grant),.rvalid(response),.rdata(data),.rerr(err),
            .take_count(consume),.idle(idle[k]),.err0(e0[k]),.err_hi0(hi[k]),.err1(e1[k]),
            .out_valid(valid[k]),.out_bad_span(bad[k]),.out_pc0(pc0[k]),.out_pc1(pc1[k]),
            .out_raw0(raw0[k]),.out_raw1(raw1[k]),.out_is16(short_op[k]),.out_pred_taken(pred[k]),
            .out_pred_target0(target0[k]),.out_pred_target1(target1[k]));
    end
    initial begin
        count=0; redirects=0; repeated=0; dual=0; taken=0; stale=0; first=0; simultaneous=0;
        repeat(3) @(negedge clk);
        for(integer n=0;n<20000;n++) begin
            resetn=n%997!=0;
            if (!resetn) count=0;
            flush=$urandom_range(6)==0;
            issue=$urandom_range(4)!=0;
            grant=$urandom_range(3)!=0;
            response=count>0 && $urandom_range(3)!=0;
            data={$urandom,$urandom};
            err=$urandom_range(15)==0 ? $urandom : 0;
            pc=$urandom;
            tail=$urandom_range(9)==0;
            hint={$urandom,$urandom};
            #1;
            consume=(!resetn || flush || !valid[0][0]) ? 0 : $urandom_range(valid[0][1] ? 2 : 1);
            @(posedge clk);
            delayed <= hint;
            if (resetn && impl[1].q.meta_write) begin
                writes++;
                if (impl[1].q.pred_write) payload_writes++;
            end
            if (req[0] && grant) count++;
            if (response) count--;
            if (flush && req[0] && grant) redirects++;
            if (flush && last_flush) repeated++;
            if (impl[1].q.meta_write && impl[1].q.write_data) simultaneous++;
            if (response && impl[1].q.stale!=0) stale++;
            last_flush=flush;
            #2;
            if ({valid[0],bad[0],req[0],ready[0],idle[0],e0[0],hi[0],e1[0]} !==
                {valid[1],bad[1],req[1],ready[1],idle[1],e0[1],hi[1],e1[1]})
                $fatal(1,"control mismatch at %d",n);
            if (valid[0][0]) begin
                first++;
                if (pred[0][0]) taken++;
                if ({pc0[0],raw0[0],short_op[0][0],pred[0][0],(pred[0][0] || !SPARSE ? target0[0] : 32'b0)} !==
                    {pc0[1],raw0[1],short_op[1][0],pred[1][0],(pred[1][0] || !SPARSE ? target0[1] : 32'b0)})
                    $fatal(1,"first slot mismatch at %d",n);
            end
            if (valid[0][1]) begin
                dual++;
                if ({pc1[0],raw1[0],short_op[0][1],pred[0][1],(pred[0][1] || !SPARSE ? target1[0] : 32'b0)} !==
                    {pc1[1],raw1[1],short_op[1][1],pred[1][1],(pred[1][1] || !SPARSE ? target1[1] : 32'b0)})
                    $fatal(1,"second slot mismatch at %d",n);
            end
            @(negedge clk);
        end
        if (!redirects || !repeated || !dual || !taken || !stale || !simultaneous) $fatal(1,"coverage");
        if (payload_writes==0 || writes<=payload_writes) $fatal(1,"no gating coverage");
        $display("SPARSE=%0d LATE=%0d writes=%0d payload_enables=%0d",SPARSE,LATE,writes,payload_writes);
        $display("PASS LATCH=%d cycles=20000 slot0=%d dual=%d taken=%d restart=%d consecutive=%d stale=%d simultaneous=%d",
                 LATCH,first,dual,taken,redirects,repeated,stale,simultaneous);
        $finish;
    end
endmodule
