`timescale 1ns/1ps
module berr_tb;
reg clk=0,por_n=0; always #5 clk=~clk;
magpie_m1b_soc_top #(.ROM_WORDS(16),.SRAM_WORDS(16)) dut(.clk(clk),.por_n(por_n),.tck(1'b0),.tms(1'b1),.tdi(1'b0),.uart_rx_i(1'b1),.gpio_i(32'b0),.spi_sck_i(1'b0),.spi_mosi_i(1'b0),.spi_miso_i(1'b0),.spi_cs_n_i(1'b1),.i2c_scl_i(1'b1),.i2c_sda_i(1'b1),.can_rx_i(1'b1));
reg fi=0,fr=0,fw=0;
initial begin
 force dut.ierr=fi; force dut.rerr=fr; force dut.berr=fw;
 force dut.i_addr_q=32'h111; force dut.d_raddr_q=32'h222; force dut.d_waddr_q=32'h333;
 force dut.i_rresp=2'b10; force dut.d_rresp=2'b11; force dut.d_bresp=2'b10;
 force dut.u_sysctl.clr_v=1'b0; force dut.u_sysctl.clr_ovf=1'b0;
 repeat(2) @(negedge clk); por_n=1; wait(dut.sys_rst_n); @(negedge clk);
 // Three simultaneous errors: write is first, overflow signals lost events.
 fi=1; fr=1; fw=1; @(negedge clk); fi=0; fr=0; fw=0; #1;
 if(dut.u_sysctl.v_q!==1 || dut.u_sysctl.ovf_q!==1 || dut.u_sysctl.addr_q!==32'h333 || dut.u_sysctl.wr_q!==1 || dut.u_sysctl.fetch_q!==0 || dut.u_sysctl.resp_q!==2'b10) $fatal(1,"three-way priority/overflow");
 force dut.u_sysctl.clr_v=1'b1; force dut.u_sysctl.clr_ovf=1'b1; @(negedge clk);
 force dut.u_sysctl.clr_v=1'b0; force dut.u_sysctl.clr_ovf=1'b0; fi=1; fr=1;
 @(negedge clk); fi=0; fr=0; #1;
 if(dut.u_sysctl.ovf_q!==1 || dut.u_sysctl.addr_q!==32'h222 || dut.u_sysctl.wr_q!==0 || dut.u_sysctl.fetch_q!==0 || dut.u_sysctl.resp_q!==2'b11) $fatal(1,"read/fetch priority/overflow");
 force dut.u_sysctl.clr_v=1'b1; force dut.u_sysctl.clr_ovf=1'b1; @(negedge clk);
 force dut.u_sysctl.clr_v=1'b0; force dut.u_sysctl.clr_ovf=1'b0; fi=1; @(negedge clk); fi=0; #1;
 if(dut.u_sysctl.ovf_q!==0 || dut.u_sysctl.addr_q!==32'h111 || dut.u_sysctl.fetch_q!==1) $fatal(1,"fetch capture");
 fw=1; @(negedge clk); fw=0; #1; if(dut.u_sysctl.ovf_q!==1 || dut.u_sysctl.addr_q!==32'h111) $fatal(1,"valid overflow");
 // Clearing VALID and OVERFLOW as an event arrives replaces the record; nothing is
 // lost (software already read the old record), so OVERFLOW stays clear.
 force dut.u_sysctl.clr_v=1'b1; force dut.u_sysctl.clr_ovf=1'b1; fr=1;
 @(negedge clk); fr=0; #1;
 if(dut.u_sysctl.ovf_q!==0 || dut.u_sysctl.v_q!==1 || dut.u_sysctl.addr_q!==32'h222) $fatal(1,"clear/event overflow");
 $display("PASS bus error priority and overflow"); $finish;
end
initial begin #2000; $fatal(1,"timeout"); end
endmodule
