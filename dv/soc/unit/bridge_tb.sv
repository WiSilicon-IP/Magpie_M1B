`timescale 1ns/1ps
module bridge_tb;
reg clk=0,rst_n=0; always #5 clk=~clk;
reg [4:0] awid=0,arid=0; reg [31:0] awaddr=0,araddr=0,wdata=0;
reg [7:0] awlen=0,arlen=0; reg [2:0] awsize=2,arsize=2;
reg [1:0] awburst=1,arburst=1; reg awvalid=0,wlast=0,wvalid=0,bready=0,arvalid=0,rready=0; reg [3:0] wstrb=15;
wire awready,wready,bvalid,arready,rlast,rvalid; wire [4:0] bid,rid; wire [1:0] bresp,rresp; wire [31:0] rdata,reg_addr,reg_wdata; wire reg_en; wire [3:0] reg_wstrb;
axi4_to_reg dut(.clk(clk),.rst_n(rst_n),.s_axi_awid(awid),.s_axi_awaddr(awaddr),.s_axi_awlen(awlen),
`ifndef BASELINE
.s_axi_awsize(awsize),
`endif
.s_axi_awburst(awburst),.s_axi_awvalid(awvalid),.s_axi_awready(awready),.s_axi_wdata(wdata),.s_axi_wstrb(wstrb),.s_axi_wlast(wlast),.s_axi_wvalid(wvalid),.s_axi_wready(wready),.s_axi_bid(bid),.s_axi_bresp(bresp),.s_axi_bvalid(bvalid),.s_axi_bready(bready),.s_axi_arid(arid),.s_axi_araddr(araddr),.s_axi_arlen(arlen),
`ifndef BASELINE
.s_axi_arsize(arsize),
`endif
.s_axi_arburst(arburst),.s_axi_arvalid(arvalid),.s_axi_arready(arready),.s_axi_rid(rid),.s_axi_rdata(rdata),.s_axi_rresp(rresp),.s_axi_rlast(rlast),.s_axi_rvalid(rvalid),.s_axi_rready(rready),.reg_busy(1'b0),.reg_rhold(1'b0),.reg_rerr(1'b0),.reg_en(reg_en),.reg_addr(reg_addr),.reg_wstrb(reg_wstrb),.reg_wdata(reg_wdata),.reg_rdata(reg_addr),.reg_err(1'b0));
integer accesses=0; always @(posedge clk) if(reg_en) accesses=accesses+1;
task reject_read(input [1:0] burst, input [2:0] size, input integer beats);
integer n, before_count; begin
 before_count=accesses; @(negedge clk); araddr='h3c; arlen=beats-1; arburst=burst; arsize=size; arvalid=1;
 @(negedge clk); arvalid=0; rready=1; n=0;
 while(n<beats) begin @(negedge clk); if(rvalid) begin if(rresp!==2 || rdata!==0 || rlast!==(n==beats-1)) $fatal(1,"read rejection beat %0d resp=%b",n,rresp); n=n+1; end end
 @(negedge clk); rready=0; if(accesses!=before_count) $fatal(1,"rejected read reached register bus");
end endtask
task reject_write(input [1:0] burst, input [2:0] size);
integer before_count; begin
 before_count=accesses; @(negedge clk); awaddr='h3c; awlen=0; awburst=burst; awsize=size; awvalid=1;
 @(negedge clk); awvalid=0; wvalid=1; wlast=1;
 @(negedge clk); wvalid=0; wlast=0; #1; if(!bvalid || bresp!==2) $fatal(1,"write rejection resp %b",bresp);
 if(accesses!=before_count) $fatal(1,"rejected write reached register bus"); bready=1; @(negedge clk); bready=0;
end endtask
integer test;
initial begin
 if (!$value$plusargs("case=%d",test)) $fatal(1,"missing case");
 repeat(2) @(negedge clk); rst_n=1;
 case(test)
 1: begin reject_read(2,2,4); reject_write(2,2); end
 2: begin reject_read(1,0,1); reject_read(1,1,1); reject_read(1,3,1); reject_write(1,0); reject_write(1,1); reject_write(1,3); end
 endcase
 $display("PASS bridge case %0d",test); $finish;
end
initial begin #10000; $fatal(1,"timeout"); end
endmodule
