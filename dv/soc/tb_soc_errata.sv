`timescale 1ns/1ps
module tb_soc_errata;
reg clk=0, por_n=0, tck=0, tms=1, tdi=0; wire tdo;
always #5 clk=~clk;
magpie_m1b_soc_top dut(.clk(clk),.por_n(por_n),.tck(tck),.tms(tms),.tdi(tdi),.tdo(tdo),.uart_rx_i(1'b1),.gpio_i(32'b0),.spi_sck_i(1'b0),.spi_mosi_i(1'b0),.spi_miso_i(1'b1),.spi_cs_n_i(1'b1),.i2c_scl_i(1'b1),.i2c_sda_i(1'b1),.can_rx_i(1'b1));
localparam [4:0] IR_IDCODE=1, IR_DTMCS=16, IR_DMI=17;
localparam [1:0] DMI_OP_NOP=0,DMI_OP_READ=1,DMI_OP_WRITE=2;
task tap_step(input reg m,input reg d,output reg o);
 begin tms=m; tdi=d; tck=0; #40; o=tdo; tck=1; #40; tck=0; end
endtask
    task tap_step_ignore;
        input tms_i;
        input tdi_i;
        reg tdo_unused;
        begin
            tap_step(tms_i, tdi_i, tdo_unused);
        end
    endtask

    task jtag_reset_to_rti;
        integer i;
        begin
            for (i = 0; i < 6; i = i + 1)
                tap_step_ignore(1'b1, 1'b0);
            tap_step_ignore(1'b0, 1'b0);
        end
    endtask

    task jtag_shift_ir;
        input [4:0] ir;
        integer i;
        begin
            tap_step_ignore(1'b1, 1'b0);
            tap_step_ignore(1'b1, 1'b0);
            tap_step_ignore(1'b0, 1'b0);
            tap_step_ignore(1'b0, 1'b0);
            for (i = 0; i < 5; i = i + 1)
                tap_step_ignore((i == 4), ir[i]);
            tap_step_ignore(1'b1, 1'b0);
            tap_step_ignore(1'b0, 1'b0);
        end
    endtask

    task jtag_shift_dr;
        input [40:0] data_in;
        input integer length;
        output [40:0] data_out;
        integer i;
        reg tdo_bit;
        begin
            data_out = 41'd0;
            tap_step_ignore(1'b1, 1'b0);
            tap_step_ignore(1'b0, 1'b0);
            tap_step_ignore(1'b0, 1'b0);
            for (i = 0; i < length; i = i + 1) begin
                tap_step((i == length - 1), data_in[i], tdo_bit);
                data_out[i] = tdo_bit;
            end
            tap_step_ignore(1'b1, 1'b0);
            tap_step_ignore(1'b0, 1'b0);
        end
    endtask

    task jtag_read_idcode;
        output [31:0] idcode;
        reg [40:0] scan_out;
        begin
            jtag_shift_ir(IR_IDCODE);
            jtag_shift_dr(41'd0, 32, scan_out);
            idcode = scan_out[31:0];
        end
    endtask

    task jtag_read_dtmcs;
        output [31:0] dtmcs;
        reg [40:0] scan_out;
        begin
            jtag_shift_ir(IR_DTMCS);
            jtag_shift_dr(41'd0, 32, scan_out);
            dtmcs = scan_out[31:0];
        end
    endtask

    task jtag_dmi_op;
        input [6:0] addr;
        input [31:0] data;
        input [1:0] op;
        output [31:0] out_data;
        output [1:0] out_stat;
        reg [40:0] scan_in;
        reg [40:0] scan_out;
        begin
            jtag_shift_ir(IR_DMI);
            scan_in = {addr, data, op};
            jtag_shift_dr(scan_in, 41, scan_out);
            out_data = scan_out[33:2];
            out_stat = scan_out[1:0];
        end
    endtask

    task jtag_dmi_write;
        input [6:0] addr;
        input [31:0] data;
        reg [31:0] unused_data;
        reg [1:0] unused_stat;
        begin
            jtag_dmi_op(addr, data, DMI_OP_WRITE, unused_data, unused_stat);
        end
    endtask

    task jtag_dmi_read;
        input [6:0] addr;
        output [31:0] data;
        reg [31:0] unused_data;
        reg [1:0] stat;
        begin
            jtag_dmi_op(addr, 32'd0, DMI_OP_READ, unused_data, stat);
            jtag_dmi_op(7'd0, 32'd0, DMI_OP_NOP, data, stat);
            if (stat != 2'd0) begin
                $error("JTAG DMI read dmistat=%0d addr=%h", stat, addr);
                $finish;
            end
        end
    endtask


reg [31:0] v; integer i;
integer resume_pulses = 0;
always @(posedge clk) if (dut.dm_resume_req) resume_pulses <= resume_pulses + 1;
integer prior_pulses;
initial begin
 dut.g_bmem.u_rom.mem[0]=32'h0000006f;
`ifdef SBA_TEST
 if ($test$plusargs("sba")) begin
   dut.g_bmem.u_rom.mem[0]=32'h200000b7; // lui x1,0x20000
   dut.g_bmem.u_rom.mem[1]=32'h00110113; // addi x2,x2,1
   dut.g_bmem.u_rom.mem[2]=32'h0020a023; // sw x2,0(x1)
   dut.g_bmem.u_rom.mem[3]=32'h1000a183; // lw x3,256(x1)
   dut.g_bmem.u_rom.mem[4]=32'h0030a223; // sw x3,4(x1)
   dut.g_bmem.u_rom.mem[5]=32'hff1ff06f; // jal -16
 end
`endif
 repeat(5) @(negedge clk); por_n=1; repeat(30) @(negedge clk);
 jtag_reset_to_rti(); jtag_read_idcode(v); if(v!==32'h10a98ad3) $fatal(1,"IDCODE %h",v);
 jtag_dmi_read(7'h11,v); if(v[3:0]!==2) $fatal(1,"DMSTATUS %h",v);
 jtag_dmi_write(7'h10,32'h00000001);
 jtag_dmi_write(7'h10,32'h80000001);
 jtag_dmi_read(7'h11,v); if(!v[8]) $fatal(1,"halt failed %h",v);
 jtag_dmi_write(7'h17,32'h00221000);
 jtag_dmi_read(7'h16,v); if(v[10:8]!==0) $fatal(1,"command error %h",v);
 jtag_dmi_read(7'h04,v); if(v!==0) $fatal(1,"x0 %h",v);
 $display("PASS JTAG IDCODE dmstatus halt read x0");
 jtag_dmi_write(7'h10,32'h40000001); jtag_dmi_read(7'h11,v);
 if(v[8] || !v[16]) $fatal(1,"resume %h",v);
 $display("PASS JTAG resume");
`ifdef SBA_TEST
 if ($test$plusargs("sba")) begin
   jtag_dmi_read(7'h38,v); if (v !== 32'h20040407) $fatal(1,"SBCS reset %h",v);
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_write(7'h3c,32'h12345678);
   jtag_dmi_write(7'h38,32'h00140000);
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_read(7'h3c,v); if(v !== 32'h12345678) $fatal(1,"SBA word %h",v);
   jtag_dmi_write(7'h39,32'h20000004);
   jtag_dmi_read(7'h3c,v); if(v !== 32'h12345678) $fatal(1,"CPU did not observe SBA write %h",v);
   jtag_dmi_write(7'h39,32'h10007ffc);
   jtag_dmi_read(7'h3c,v); if(v !== 32'h53590101) $fatal(1,"SBA IPID %h",v);
   jtag_dmi_write(7'h39,32'h00000000);
   jtag_dmi_read(7'h3c,v); if(v !== 32'h200000b7) $fatal(1,"SBA ROM %h",v);
   jtag_dmi_write(7'h38,32'h00040000);
   jtag_dmi_write(7'h39,32'h10007004);
   jtag_dmi_write(7'h3c,32'h00000009);
   jtag_dmi_write(7'h38,32'h00140000);
   jtag_dmi_write(7'h39,32'h30000000);
   jtag_dmi_read(7'h38,v); if(v[14:12] !== 2) $fatal(1,"SBA DECERR %h",v);
   if(dut.berr_evt || dut.irq_berr) $fatal(1,"SBA raised bus interrupt");
   jtag_dmi_write(7'h38,32'h00147000);
   jtag_dmi_write(7'h39,32'h10007004);
   jtag_dmi_read(7'h3c,v); if(v[0]) $fatal(1,"SBA set BERR_STAT %h",v);
   jtag_dmi_write(7'h39,32'h20000102);
   jtag_dmi_read(7'h38,v); if(v[14:12] !== 3) $fatal(1,"SBA alignment %h",v);
   jtag_dmi_write(7'h38,32'h00167000);
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_read(7'h38,v); if(v[14:12] !== 4) $fatal(1,"SBA size %h",v);
   jtag_dmi_write(7'h38,32'h00007000);
   for(i=0;i<4;i=i+1) begin
     jtag_dmi_write(7'h39,32'h20000100+i);
     jtag_dmi_write(7'h3c,32'h000000a0+i);
   end
   jtag_dmi_write(7'h38,32'h00140000);
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_read(7'h3c,v); if(v !== 32'ha3a2a1a0) $fatal(1,"SBA byte lanes %h",v);
   jtag_dmi_write(7'h38,32'h00100000);
   for(i=0;i<4;i=i+1) begin
     jtag_dmi_write(7'h39,32'h20000100+i);
     jtag_dmi_read(7'h3c,v); if(v !== 32'ha0+i) $fatal(1,"SBA byte read %0d %h",i,v);
   end
   jtag_dmi_write(7'h38,32'h00020000);
   for(i=0;i<2;i=i+1) begin
     jtag_dmi_write(7'h39,32'h20000100+2*i);
     jtag_dmi_write(7'h3c,32'h0000b0b0+i);
   end
   jtag_dmi_write(7'h38,32'h00140000);
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_read(7'h3c,v); if(v !== 32'hb0b1b0b0) $fatal(1,"SBA half lanes %h",v);
   jtag_dmi_write(7'h38,32'h00120000);
   for(i=0;i<2;i=i+1) begin
     jtag_dmi_write(7'h39,32'h20000100+2*i);
     jtag_dmi_read(7'h3c,v); if(v !== 32'hb0b0+i) $fatal(1,"SBA half read %0d %h",i,v);
   end
   jtag_dmi_write(7'h38,32'h00050000);
   jtag_dmi_write(7'h39,32'h20000200);
   for(i=0;i<64;i=i+1) jtag_dmi_write(7'h3c,32'habc00000+i);
   jtag_dmi_write(7'h38,32'h00158000);
   jtag_dmi_write(7'h39,32'h20000200);
   for(i=0;i<64;i=i+1) begin
     jtag_dmi_read(7'h3c,v); if(v !== 32'habc00000+i) $fatal(1,"SBA burst %0d %h",i,v);
   end
   jtag_dmi_write(7'h38,32'h00140000);
   jtag_dmi_write(7'h39,32'h20000000);
   jtag_dmi_read(7'h3c,v); if(v < 10) $fatal(1,"CPU SRAM loop %h",v);
   // Hold arbitration to exercise accesses while the AXI request is outstanding.
   force dut.sb_ar_allow=1'b0;
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_read(7'h38,v); if(!v[21]) $fatal(1,"SBA busy not set %h",v);
   jtag_dmi_write(7'h3c,32'hdeadbeef);
   jtag_dmi_read(7'h38,v); if(!v[22]) $fatal(1,"SBA busyerror absent %h",v);
   release dut.sb_ar_allow;
   repeat(50) @(negedge clk);
   jtag_dmi_write(7'h38,32'h00540000);
   jtag_dmi_read(7'h38,v); if(v[22]) $fatal(1,"SBA busyerror W1C %h",v);
   force dut.sb_ar_allow=1'b0;
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_write(7'h10,0);
   jtag_dmi_read(7'h39,v); if(v !== 0) $fatal(1,"SBA inactive address %h",v);
   release dut.sb_ar_allow;
   repeat(50) @(negedge clk);
   jtag_dmi_write(7'h10,1);
   jtag_dmi_read(7'h3c,v); if(v !== 0) $fatal(1,"SBA stale response %h",v);
   jtag_dmi_write(7'h38,32'h00140000);
   force dut.sb_ar_allow=1'b0;
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_write(7'h10,3);
   if(!dut.sys_rst_n || !dut.sb_busy) $fatal(1,"reset before SBA drained");
   release dut.sb_ar_allow;
   repeat(50) @(negedge clk);
   if(dut.sys_rst_n) $fatal(1,"ndmreset not asserted after SBA drain");
   jtag_dmi_write(7'h10,1);
   repeat(50) @(negedge clk);
   jtag_dmi_read(7'h3c,v); if(v !== 32'hb0b1b0b0) $fatal(1,"SBA lost response on ndmreset %h",v);
   force dut.sb_ar_allow=1'b0;
   jtag_dmi_write(7'h39,32'h20000100);
   force dut.wdt_rst=1'b1;
   repeat(2) @(negedge clk); release dut.wdt_rst;
   repeat(20) @(negedge clk);
   if(!dut.sys_rst_n || !dut.sb_busy) $fatal(1,"WDT reset before SBA drained");
   release dut.sb_ar_allow;
   wait(!dut.sys_rst_n);
   wait(dut.sys_rst_n);
   repeat(10) @(negedge clk);
   jtag_dmi_read(7'h3c,v); if(v !== 32'hb0b1b0b0) $fatal(1,"SBA lost response on WDT reset %h",v);
   jtag_dmi_write(7'h10,32'h80000001);
   jtag_dmi_read(7'h11,v); if(!v[8]) $fatal(1,"halt before SBA read %h",v);
   jtag_dmi_write(7'h39,32'h20000100);
   jtag_dmi_read(7'h3c,v); if(v !== 32'hb0b1b0b0) $fatal(1,"SBA while halted %h",v);
   $display("PASS SBA word byte half burst ROM APB errors busy reset concurrent CPU");
 end
`endif
 if ($test$plusargs("errata_0005")) begin
   jtag_dmi_write(7'h10,32'h80000001);
   jtag_dmi_read(7'h11,v); if (v[17:16] !== 2'b11) $fatal(1,"resume ack lost %h",v);
   $display("PASS errata_0005");
 end
 if ($test$plusargs("errata_0006")) begin
   jtag_dmi_write(7'h10,32'h80000001);
   prior_pulses = resume_pulses;
   jtag_dmi_write(7'h10,32'hc0000001);
   jtag_dmi_read(7'h11,v); if (resume_pulses != prior_pulses || !v[8]) $fatal(1,"halt priority %h",v);
   $display("PASS errata_0006");
 end
 if ($test$plusargs("errata_0007")) begin
   jtag_dmi_write(7'h10,32'h80000001);
   jtag_dmi_write(7'h04,32'h12345678);
   jtag_dmi_write(7'h17,32'h00241000);
   jtag_dmi_read(7'h16,v); if (v[10:8] !== 3'd2) $fatal(1,"postexec %h",v);
   jtag_dmi_read(7'h04,v); if (v !== 32'h12345678) $fatal(1,"postexec side effect %h",v);
   $display("PASS errata_0007");
 end
 if ($test$plusargs("errata_0004")) begin
   jtag_dmi_write(7'h04,32'h12345678);
   jtag_dmi_write(7'h17,32'hff000000);
   jtag_dmi_write(7'h10,32'h00000000);
   jtag_dmi_read(7'h04,v); if (v !== 0) $fatal(1,"inactive data0 %h",v);
   jtag_dmi_write(7'h05,32'h87654321);
   jtag_dmi_read(7'h05,v); if (v !== 0) $fatal(1,"inactive data1 %h",v);
   jtag_dmi_read(7'h16,v); if (v[12] || v[10:8] !== 0) $fatal(1,"inactive abstractcs %h",v);
   $display("PASS errata_0004");
 end
 if ($test$plusargs("command_reset")) begin
   jtag_dmi_write(7'h10,32'h80000001);
   jtag_dmi_read(7'h11,v); if(!v[8]) $fatal(1,"halt before reset %h",v);
   jtag_dmi_write(7'h04,32'hcafe1234);
   fork
     begin
       wait(dut.u_dtm.pending_dmi_op_r && dut.u_dtm.pending_dmi_addr_r == 7'h17);
       @(negedge clk); force dut.wdt_rst=1'b1;
       @(negedge clk); release dut.wdt_rst;
     end
     jtag_dmi_write(7'h17,32'h00221000);
   join
   jtag_dmi_read(7'h16,v); if(v[10:8]!==4 || v[12]) $fatal(1,"reset command abstractcs %h",v);
   jtag_dmi_read(7'h04,v); if(v!==32'hcafe1234) $fatal(1,"stale data %h",v);
   jtag_dmi_write(7'h16,32'h700); jtag_dmi_write(7'h10,32'h80000001);
   jtag_dmi_write(7'h17,32'h00221000); jtag_dmi_read(7'h16,v);
   if(v[10:8]!==0) $fatal(1,"next command %h",v);
   jtag_dmi_read(7'h04,v); if(v!==0) $fatal(1,"next command data %h",v);
   $display("PASS reset aborted command; next command succeeds");
 end
 if ($test$plusargs("resume_reset")) begin
   jtag_dmi_write(7'h10,32'h80000001);
   jtag_dmi_read(7'h11,v); if(!v[8]) $fatal(1,"halt before resume reset %h",v);
   fork
     begin
       wait(dut.u_dtm.pending_dmi_op_r && dut.u_dtm.pending_dmi_addr_r == 7'h10);
       @(negedge clk); force dut.wdt_rst=1'b1;
       @(negedge clk); release dut.wdt_rst;
     end
     jtag_dmi_write(7'h10,32'h40000001);
   join
   jtag_dmi_read(7'h11,v); if(v[17:16]!==0) $fatal(1,"stale resume ack %h",v);
   $display("PASS reset aborted resume with no stale ack");
 end
 $finish;
end
initial begin #10000000; $fatal(1,"timeout"); end
endmodule
