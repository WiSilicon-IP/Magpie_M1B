// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Compare every word and all five read ports after changes in the transparent phase.
module tb_rf;
bit clk,resetn,we,y_we,dbg_acc_en,dbg_acc_write;
bit [4:0] rs1_idx,rs2_idx,ys1_idx,ys2_idx,dbg_acc_idx,rd_idx,yd_idx;
bit [31:0] rd_data,yd_data,dbg_acc_wdata;
wire [31:0] rs1_data,rs2_data,ys1_data,ys2_data,dbg_acc_rdata;
wire [31:0] a,b,c,d,e;
rfu #(.RF_LATCH(1)) dut(.*);
rfu ref0(.rs1_data(a),.rs2_data(b),.ys1_data(c),.ys2_data(d),.dbg_acc_rdata(e),.*);
always #5 clk=!clk;
initial begin
    repeat(3) @(negedge clk);
    for(int n=0;n<20000;n++) begin
        resetn=(n%499!=0);
        {we,y_we,dbg_acc_en,dbg_acc_write,rs1_idx,rs2_idx,ys1_idx,ys2_idx,dbg_acc_idx}=$urandom;
        {rd_idx,yd_idx}=$urandom;
        if(n%4==0) begin we=1; y_we=1; yd_idx=rd_idx; end
        if(n%7==0) rd_idx=0;
        rd_data=$urandom;yd_data=$urandom;dbg_acc_wdata=$urandom;
        @(posedge clk); #1;
        {rd_idx,yd_idx,we,y_we,dbg_acc_write,dbg_acc_en}=$urandom;
        rd_data=$urandom;yd_data=$urandom;dbg_acc_wdata=$urandom;
        #2;
        for(int i=0;i<32;i++) if(dut.regs[i]!==ref0.regs[i]) $fatal(1,"row=%0d n=%0d dut=%h ref=%h",i,n,dut.regs[i],ref0.regs[i]);
        if({a,b,c,d,e}!=={rs1_data,rs2_data,ys1_data,ys2_data,dbg_acc_rdata}) $fatal(1,"ports");
        @(negedge clk);
    end
    $display("PASS 20000 RF differential cycles"); $finish;
end
endmodule
