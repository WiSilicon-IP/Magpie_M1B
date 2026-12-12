`timescale 1ns/1ps
// soc_rstgen unit test.
//  dut   (WDT_ASYNC=0): registered watchdog / debug requests (original checks); the
//                       asynchronous inputs are ignored.
//  dut_a (WDT_ASYNC=1): HSR-SYS-08 / R19 — with the clock stopped, an asynchronous
//                       watchdog request pulls sys_rst_n low and the error rails to
//                       "error"; after the clock returns the reset is held HOLD cycles
//                       and released synchronously; cause bit1 and flag bit4 are kept.
module reset_tb;
reg clk=0, clk_en=1, por_n=0, wdt=0, dbg=0; always #5 clk = clk_en ? ~clk : clk;
reg a_rst=0, a_req=0, a_err=0;
reg [3:0] cclr=0; reg [15:0] sclr=0;
wire sys, por, sys_a, por_a; wire [3:0] cause, cause_a; wire [15:0] flags, flags_a; wire [2:0] sysf, sysf_a;
wire [1:0] err, err_a;
soc_rstgen #(.HOLD(3)) dut (.clk(clk), .por_n(por_n), .wdt_req(wdt), .dbg_req(dbg), .safety_req(1'b0),
  .safety_evt(16'h0), .sys_evt(3'b0), .cause_clr(4'b0), .safety_clr(16'h0), .sys_clr(3'b0),
  .wdt_arst_req_a_i(a_rst), .wdt_safety_req_a_i(a_req), .wdt_err_a_i(a_err),
  .sys_rst_n(sys), .por_rst_n_o(por), .rst_cause(cause), .safety_flags(flags), .sys_flags(sysf), .safety_err_o(err));
soc_rstgen #(.HOLD(3), .WDT_ASYNC(1)) dut_a (.clk(clk), .por_n(por_n), .wdt_req(1'b0), .dbg_req(1'b0), .safety_req(1'b0),
  .safety_evt(16'h0), .sys_evt(3'b0), .cause_clr(cclr), .safety_clr(sclr), .sys_clr(3'b0),
  .wdt_arst_req_a_i(a_rst), .wdt_safety_req_a_i(a_req), .wdt_err_a_i(a_err),
  .sys_rst_n(sys_a), .por_rst_n_o(por_a), .rst_cause(cause_a), .safety_flags(flags_a), .sys_flags(sysf_a), .safety_err_o(err_a));
integer n;
initial begin
 repeat(2) @(negedge clk); por_n=1; wait(sys); @(negedge clk); wdt=1; #1;
 if(sys!==1) $fatal(1,"request asserted before clock");
 @(posedge clk); #1; if(sys!==0) $fatal(1,"request not sampled");
 @(negedge clk); wdt=0; wait(sys); @(negedge clk); dbg=1; #1;
 if(sys!==1) $fatal(1,"debug asserted before clock");
 @(posedge clk); #1; if(sys!==0) $fatal(1,"debug not sampled");
 @(negedge clk); dbg=0; wait(sys && sys_a); @(negedge clk);
 // ---- R19: clock stopped
 if (cause_a[1] !== 0 || flags_a !== 0 || err_a !== 2'b01) $fatal(1,"async dut not idle cause=%b flags=%h err=%b",cause_a,flags_a,err_a);
 clk_en=0; #23;
 a_err=1; #1; if (err_a !== 2'b10) $fatal(1,"wdt_err not on the rails without clock: %b",err_a);
 if (err !== 2'b01 || sys !== 1) $fatal(1,"WDT_ASYNC=0 instance reacted to async inputs");
 a_err=0; #1; if (err_a !== 2'b01) $fatal(1,"rails did not follow wdt_err back: %b",err_a);
 a_req=1; #1; if (err_a !== 2'b10 || flags_a[4] !== 1) $fatal(1,"safety request not captured without clock err=%b flags=%h",err_a,flags_a);
 a_req=0; #1; if (err_a !== 2'b10 || flags_a[4] !== 1) $fatal(1,"safety request flag not sticky");
 if (sys_a !== 1) $fatal(1,"safety request must not reset by itself");
 a_rst=1; #1; if (sys_a !== 0) $fatal(1,"no asynchronous reset with the clock stopped");
 if (cause_a[1] !== 1) $fatal(1,"watchdog cause not set asynchronously");
 #40; a_rst=0; #20; if (sys_a !== 0) $fatal(1,"reset released without a clock");
 if (sys !== 1) $fatal(1,"WDT_ASYNC=0 instance was reset by the async request");
 clk_en=1; n=0;
 while (!sys_a && n < 20) begin @(posedge clk); #1; n=n+1; end
 if (n < 3 || n > 6) $fatal(1,"reset hold after clock restart = %0d cycles (HOLD=3)", n);
 if (cause_a[1] !== 1 || flags_a[4] !== 1 || err_a !== 2'b10) $fatal(1,"cause/flag lost over the reset");
 @(negedge clk); cclr=4'b0010; sclr=16'h0010; @(negedge clk); cclr=0; sclr=0; @(negedge clk);
 if (cause_a[1] !== 0 || flags_a[4] !== 0 || err_a !== 2'b01) $fatal(1,"clear failed cause=%b flags=%h err=%b",cause_a,flags_a,err_a);
 $display("PASS reset async watchdog path");
 $display("PASS reset registered requests"); $finish;
end
initial begin #3000; $fatal(1,"timeout"); end
endmodule
