// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// A younger JALR repeatedly redirects to a trained JAL. Reject one redirect
// request after warm-up, then check that its retry may use the BTB again.
module tb_redirect #(parameter integer CSEL=1, PIPE_BP=1, SPAN=0, SPARSE=0);
    bit clk, resetn, valid;
    always #5 clk = !clk;
    wire req, trap, dreq, c0, c1;
    wire [31:0] addr, pc0, pc1;
    logic [63:0] data;
    integer redirects=0, predictions=0, commits=0, pairs=0, retries=0;
    logic [31:0] expected=0;
    wire drop = resetn && dut.x_redirect && req && addr==24 && redirects==5;
    integer tail_stalls=0, tail_grants=0;
    bit stall_tail;
    // A trained 32-bit JAL at offset 6 needs the next block before its target.
    wire refuse_tail = SPAN && req && dut.g_block.is_tail && !stall_tail;
    wire grant = !drop && !refuse_tail;
    bit retry, check_prediction;
    core #(.ISSUE_WIDTH(2), .FETCH64(1), .Y_CARRY_SELECT(CSEL),
           .IBUF_SPARSE(SPARSE),.PIPELINED_BTB(PIPE_BP)) dut (
        .clk(clk),.resetn(resetn),.reset_pc(0),.i_req(req),.i_addr(addr),
        .i_gnt(grant),.i_rvalid(valid),.i_rdata(data),.i_err(2'b0),
        .d_req(dreq),.d_gnt(1'b1),.d_rvalid(1'b0),.d_rdata(0),.d_err(1'b0),
        .irq_external_pulse(1'b0),.mtip(1'b0),.msip(1'b0),.meip(1'b0),.nmi_i(1'b0),
        .dm_halt_req(1'b0),.dm_resume_req(1'b0),.dm_acc_en(1'b0),.dm_acc_write(1'b0),
        .dm_acc_regno(16'b0),.dm_acc_wdata(0),.bp_ext_taken_i(1'b0),.bp_ext_target_i(0),
        .bp_ext_slot_i(1'b0),.bp_ext_len32_i(1'b0),
        .c_valid(c0),.c_pc(pc0),.c1_valid(c1),.c1_pc(pc1),.t_valid(trap));

    task automatic retire(input logic [31:0] pc);
        if (pc !== expected) $fatal(1,"expected %h, got %h",expected,pc);
        if (SPAN) expected = pc==6 ? 0 : pc+2;
        else expected = pc==12 ? 24 : pc==24 ? 8 : pc+4;
        commits++;
    endtask
    always @(posedge clk) begin
        valid <= resetn && req && grant;
        if (SPAN) begin
            // Three C.NOPs followed by jal x0,-6 split across the two blocks.
            data <= addr==0 ? 64'hf06f_0001_0001_0001 :
                    addr==8 ? 64'h0001_0001_0001_ffbf : 64'h00100073_00100073;
        end else case (addr)
             0: data <= 64'h00000013_01800193; // x3 = 24, nop
             8: data <= 64'h00018067_00120213; // x4++, jalr x0,0(x3)
            24: data <= 64'h00100073_ff1ff06f; // jal x0,-16, ebreak
            default: data <= 64'h00100073_00100073;
        endcase
        stall_tail <= refuse_tail;
        if (refuse_tail) tail_stalls++;
        if (stall_tail) begin
            if (req !== 1 || addr !== 8 || dut.g_block.is_tail !== 1 || !grant)
                $fatal(1,"stalled tail request changed");
            tail_grants++;
        end
        retry <= drop;
        check_prediction <= retry;
        if (resetn) begin
            if (trap || dreq) $fatal(1,"unexpected fault or data access");
            if (dut.x_redirect && req && addr==24) begin
                redirects <= redirects+1;
                if (PIPE_BP && dut.fa_taken !== 0) $fatal(1,"stale prediction");
            end
            if (PIPE_BP && check_prediction && (dut.fa_taken !== 1 || addr !== 8))
                $fatal(1,"delayed prediction");
            if (retry) begin
                if (req !== 1 || addr !== 24 || (!PIPE_BP && dut.fa_taken !== 1))
                    $fatal(1,"blocked redirect lost address or trained prediction");
                retries++;
            end
            if ((PIPE_BP || (req && grant)) && dut.fa_taken) predictions++;
            if (c0) retire(pc0);
            if (c1) begin retire(pc1); pairs++; end
        end
    end
    initial begin
        repeat (4) @(negedge clk);
        resetn=1;
        repeat (200) @(negedge clk);
        if (SPAN) begin
            if (commits<80 || tail_stalls<10 || tail_grants<10 || predictions<10)
                $fatal(1,"span %d %d %d %d", commits,tail_stalls,tail_grants,predictions);
            $display("PASS PIPE_BP=%0d spanning jumps=%0d",PIPE_BP,tail_grants);
        end else if (commits != 146 || retries != 1 || !predictions || pairs < 10)
            $fatal(1,"coverage %d %d %d %d", commits,retries,predictions,pairs);
        $display("PASS CSEL=%0d PIPE_BP=%0d commits=%0d redirects=%0d",CSEL,PIPE_BP,commits,redirects);
        $finish;
    end
endmodule
