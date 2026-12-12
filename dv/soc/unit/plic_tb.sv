`timescale 1ns/1ps
module plic_tb;
  reg clk=0, rst_n=0, en=0; always #5 clk=~clk;
  reg [15:1] src=0; reg [31:0] addr=0, wdata=0; reg [3:0] wstrb=0;
  wire [31:0] rdata; wire meip;
  soc_plic dut(clk,rst_n,src,en,addr,wdata,wstrb,rdata,meip);
  task wr(input [31:0] a,d, input [3:0] s); begin
    @(negedge clk); en=1; addr=a; wdata=d; wstrb=s;
    @(negedge clk); en=0; wstrb=0;
  end endtask
  task checkrd(input [31:0] a, expected); begin
    @(negedge clk); en=1; addr=a; wstrb=0; #1;
    if (rdata !== expected) $fatal(1,"addr %h got %h expected %h",a,rdata,expected);
    @(negedge clk); en=0;
  end endtask
  integer test;
  initial begin
    if (!$value$plusargs("case=%d",test)) $fatal(1,"missing case");
    repeat(2) @(negedge clk); rst_n=1;
    case(test)
      1: begin
        wr(4,3,1); wr('h2000,2,15); src[1]=1; repeat(2) @(negedge clk);
        wr('h200000,3,1); if (meip !== 0) $fatal(1,"threshold did not mask MEIP");
        checkrd('h200004,1);
      end
      2: begin
        wr(4,3,1); wr('h2000,2,15); src[1]=1; repeat(2) @(negedge clk);
        checkrd('h200004,1); wr('h2000,0,1); wr('h200004,1,1);
        repeat(2) @(negedge clk); checkrd('h1000,0);
        wr('h2000,2,1); repeat(2) @(negedge clk); checkrd('h1000,0);
        wr('h200004,1,1); repeat(2) @(negedge clk); checkrd('h1000,2);
      end
      3: begin wr('h2000,'h8002,15); wr('h2000,0,1); checkrd('h2000,'h8000); end
      4: begin
        wr(4,3,1); wr('h2000,2,15); src[1]=1; repeat(2) @(negedge clk);
        checkrd('h0d200004,0); checkrd('h0c200004,1);
        wr('h0d200004,1,1); repeat(2) @(negedge clk); checkrd('h1000,0);
      end
      default: $fatal(1,"unknown case");
    endcase
    $display("PASS plic case %0d",test); $finish;
  end
endmodule
