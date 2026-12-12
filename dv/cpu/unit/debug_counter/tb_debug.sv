// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
module tb_debug #(parameter integer LATCH=0);
    bit clk, resetn, write, enable, valid;
    bit [15:0] addr;
    bit [31:0] data;
    wire [1:0] halted, error, req;
    wire [31:0] value[0:1];
    for (genvar i=0;i<2;i++) begin : g
        core #(.DEBUG_EN(1),.PMP_ENTRIES(8),.ISSUE_WIDTH(2),.FETCH64(1),
               .RF_LATCH(LATCH),.IBUF_LATCH(LATCH),.DBG_PARALLEL(i),.INSTRET_FAST(i)) dut(
            .clk(clk),.resetn(resetn),.reset_pc(0),.i_req(req[i]),.i_gnt(1'b1),
            .i_rvalid(valid),.i_rdata({2{32'h13}}),.i_err(2'b0),
            .d_gnt(1'b1),.d_rvalid(1'b0),.d_rdata(0),.d_err(1'b0),
            .irq_external_pulse(1'b0),.mtip(1'b0),.msip(1'b0),.meip(1'b0),.nmi_i(1'b0),
            .dm_halt_req(1'b1),.dm_resume_req(1'b0),.dm_hart_halted(halted[i]),
            .dm_acc_en(enable),.dm_acc_write(write),.dm_acc_regno(addr),
            .dm_acc_wdata(data),.dm_acc_rdata(value[i]),.dm_acc_err(error[i]),
            .bp_ext_taken_i(1'b0),.bp_ext_target_i(0),.bp_ext_slot_i(1'b0),.bp_ext_len32_i(1'b0));
    end
    task automatic tick;
        #4 clk=1; valid<=req[0]; #4 clk=0; #1;
    endtask
    task automatic put(input [15:0] a, input [31:0] d);
        addr=a; data=d; write=1; tick(); write=0; #1;
        if (error!==0 || value[0]!==value[1]) $fatal(1,"write %h",a);
    endtask
    initial begin
        repeat (3) tick();
        resetn=1;
        repeat (20) tick();
        if (halted!==3) $fatal(1,"halt failed");
        enable=1;
        for (int j=0;j<32;j++) put('h1000+j,32'hfa00_0000+j);
        put('h340,32'hdeaf_5555);
        for (int j=0;j<4;j++) begin
            put('h7a0,j); put('h7a2,32'h1234_5678+j*4);
            if (value[1]!==32'h1234_5678+j*4) $fatal(1,"trigger %d",j);
        end
        for (int a=0;a<65536;a++) begin
            addr=a; #1;
            if ((^value[1]===1'bx) || value[0]!==value[1] || error[0]!==error[1])
                $fatal(1,"read %h old=%h new=%h",addr,value[0],value[1]);
            if (error[1] !== (a>'h101f)) $fatal(1,"error %h",addr);
            if ((a>'h101f || a=='h1000) && value[1]!==0) $fatal(1,"alias %h",addr);
            if (a>'h1000 && a<='h101f && value[1]!==32'hfa00_0000+a-'h1000)
                $fatal(1,"GPR %h",addr);
        end
        $display("PASS debug latch=%0d addresses=65536",LATCH);
        $finish;
    end
endmodule
