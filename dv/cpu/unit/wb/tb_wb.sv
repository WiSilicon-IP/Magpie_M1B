// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Independent architectural scoreboard. Exercise MUL* at both signs,
// adjacent operations, dependencies, bubbles and a delayed load.
module tb_wb #(parameter integer LATCH=1, FAST=1);
    bit clk, resetn, valid;
    always #5 clk=!clk;
    wire req, dreq, dwe, c0, c1, trap;
    wire [31:0] addr, pc0, pc1, val0, val1, cause, tpc;
    wire [4:0] rd0, rd1;
    logic [63:0] data;
    logic [31:0] rom[0:4095], exp_data[0:4095], model[0:31];
    logic [4:0] exp_rd[0:4095];
    integer n=0, retired=0, wait_d=0, pairs=0, adjacent=0, cycles=0;
    bit prior_mul;
    wire grant = cycles%11 != 3;
    core #(.ISSUE_WIDTH(2),.FETCH64(1),.RF_LATCH(LATCH),.IBUF_LATCH(LATCH),
           .Y_CARRY_SELECT(1),.PIPELINED_BTB(1),.MUL_FAST_WB(FAST),.IBUF_SPARSE(1)) dut (
        .clk(clk),.resetn(resetn),.reset_pc(0),.i_req(req),.i_addr(addr),
        .i_gnt(grant),.i_rvalid(valid),.i_rdata(data),.i_err(2'b0),
        .d_req(dreq),.d_we(dwe),.d_gnt(1'b1),.d_rvalid(wait_d==1),
        .d_rdata(32'h8000_0001),.d_err(1'b0),
        .irq_external_pulse(1'b0),.mtip(1'b0),.msip(1'b0),.meip(1'b0),.nmi_i(1'b0),
        .dm_halt_req(1'b0),.dm_resume_req(1'b0),.dm_acc_en(1'b0),.dm_acc_write(1'b0),
        .dm_acc_regno(16'b0),.dm_acc_wdata(0),.bp_ext_taken_i(1'b0),.bp_ext_target_i(0),
        .bp_ext_slot_i(1'b0),.bp_ext_len32_i(1'b0),
        .c_valid(c0),.c_pc(pc0),.c_rd(rd0),.c_wdata(val0),
        .c1_valid(c1),.c1_pc(pc1),.c1_rd(rd1),.c1_wdata(val1),
        .t_valid(trap),.t_pc(tpc),.t_cause(cause));
    task automatic emit(input logic [31:0] insn, value);
        logic [4:0] dest;
        dest=insn[11:7];
        rom[n]=insn;
        exp_rd[n]=dest;
        exp_data[n]=dest==0 ? 0 : value;
        model[dest]=exp_data[n];
        n++;
    endtask
    task automatic multiply(input logic [1:0] kind, input logic [4:0] a,b,dest);
        logic signed [63:0] x,y,z;
        x={32'b0,model[a]};
        y={32'b0,model[b]};
        if (kind!=3) x[63:32]={32{x[31]}};
        if (kind==1) y[63:32]={32{y[31]}};
        z=x*y;
        emit({7'b0000001,b,a,1'b0,kind,dest,7'b0110011},kind==0 ? z[31:0] : z[63:32]);
    endtask
    task automatic check(input logic [31:0] pc,value, input logic [4:0] dest);
        if (pc!==4*retired || dest!==exp_rd[retired] || value!==exp_data[retired])
            $fatal(1,"commit %d: pc=%h x%0d=%h expected x%0d=%h",retired,pc,dest,value,exp_rd[retired],exp_data[retired]);
        retired++;
    endtask
    always @(posedge clk) begin
        valid <= resetn && req && grant;
        if (req && grant) data <= {rom[addr[13:2]+1],rom[addr[13:2]]};
        cycles++;
        if (dreq) begin
            if (dwe || wait_d!=0) $fatal(1,"unexpected transaction");
            wait_d<=6;
        end else if (wait_d>0) wait_d<=wait_d-1;
        if (resetn) begin
            if (dut.x_adv && dut.x_is_mul && prior_mul) adjacent++;
            prior_mul<=dut.x_adv && dut.x_is_mul;
            if (c0) check(pc0,val0,rd0);
            if (c1) begin check(pc1,val1,rd1); pairs++; end
            if (trap) begin
                if (cause!==3 || tpc!==4*n || retired!=n || pairs==0 || adjacent==0)
                    $fatal(1,"end %d/%d pc=%h cause=%h pairs=%d adjacent=%d",retired,n,tpc,cause,pairs,adjacent);
                $display("PASS RF=%0d FAST=%0d commits=%0d pairs=%0d adjacent=%0d cycles=%0d",LATCH,FAST,retired,pairs,adjacent,cycles);
                $finish;
            end
            if (cycles>15000) $fatal(1,"timeout");
        end
    end
    initial begin
        for (int j=0;j<4096;j++) rom[j]=32'h00100073;
        for (int j=0;j<32;j++) model[j]=0;
        emit(32'h800000b7,32'h80000000);
        emit(32'hfff00113,32'hffffffff);
        emit(32'h00002183,32'h80000001);
        multiply(1,3,2,4);
        for (int k=0;k<4;k++) begin
            multiply(k,1,2,5); multiply(k,2,3,6); multiply(k,5,6,0);
        end
        for (int i=0;i<512;i++) begin
            logic [19:0] a,b;
            a=$urandom; b=$urandom;
            emit({a,5'd1,7'h37},{a,12'b0});
            emit({b,5'd2,7'h37},{b,12'b0});
            emit(32'hffb08093,model[1]-5);
            emit(32'h00b10113,model[2]+11);
            multiply(i,1,2,5); multiply(i+1,2,1,6); multiply(i+2,5,6,7);
        end
        repeat (5) @(negedge clk);
        resetn=1;
    end
endmodule
