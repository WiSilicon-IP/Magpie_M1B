// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
`timescale 1ns/1ps
`define LS dut.g_lockstep.u_lockstep
module lane #(parameter integer D=2, BP=0, W=0)(input wire clk, output reg done);
    reg rst=0, clear_err=0, testmode=0, selftest=0;
    wire cmp, pulse, req, dreq, we;
    wire [1:0] err;
    wire [31:0] addr, wd;
    wire [31:0] daddr;
    wire [3:0] strobe;
    reg ir=0, dr=0;
    reg [31:0] data=0;
    reg [32*(1+W)-1:0] insn=0;
    integer pairs=0;
    reg pressure=0;
    reg [7:0] cycle=0;
    wire grant=rst && (!pressure || cycle[1:0]==0);
    reg held=0;
    reg [68:0] payload;
    always @(posedge clk) begin
        cycle <= cycle+1;
        if (rst && held && (!dreq || {daddr,we,strobe,wd}!==payload)) $fatal(1,"unstable request");
        held <= rst && dreq && !grant;
        payload <= {daddr,we,strobe,wd};
        if (rst && dut.u_main.c1_valid) pairs <= pairs+1;
    end
    integer commits=0, stores=0;
    // Increment x1, store it, load it to x2, loop.
    always @(posedge clk) begin
        ir <= rst && req;
        dr <= grant && dreq;
        if (grant && dreq && we) begin
            data <= wd;
            stores <= stores+1;
        end
        if (rst && dut.u_main.c_valid) commits <= commits+1;
        if (W) begin
            case (addr[4:3])
                0: insn <= 64'h00700193_00108093;
                1: insn <= 64'h04002103_04102023;
                2: insn <= 64'h00000013_ff1ff06f;
                3: insn <= 64'h00000013_00000013;
            endcase
        end else case (addr[3:2])
            0: insn <= 32'h00108093;
            1: insn <= 32'h04102023;
            2: insn <= 32'h04002103;
            3: insn <= 32'hff5ff06f;
        endcase
    end
    cpu_m1b_dcls_top #(.ISSUE_WIDTH(W+1),.FETCH64(W),.BUS_ERR_EN(1),.LOCKSTEP(1),.LOCKSTEP_OFFSET(D),.SHADOW_BP(BP)) dut (
        .clk(clk),.clk_free(clk),.shadow_clk(clk),.clk_en(1'b1),.resetn(rst),.reset_pc(0),
        .trap(),.core_wfi(),.dm_hart_halted(),.debug_mode(),.dm_acc_rdata(),.dm_acc_err(),
        .dbg_pc(),.dbg_instr(),.dbg_state(),.shadow_clk_en(),.dbus_addr(daddr),.dbus_wstrb(strobe),
        .ibus_req(req),.ibus_addr(addr),.ibus_gnt(rst),.ibus_ready(ir),.ibus_rdata(insn),
        .dbus_req(dreq),.dbus_we(we),.dbus_wdata(wd),.dbus_gnt(grant),.dbus_ready(dr),.dbus_rdata(data),
        .irq_external_pulse(1'b0),.mtip(1'b0),.msip(1'b0),.meip(1'b0),.nmi_i(1'b0),
        .ibus_err('0),.dbus_err(1'b0),.dm_halt_req(1'b0),.dm_resume_req(1'b0),
        .dm_acc_en(1'b0),.dm_acc_write(1'b0),.dm_acc_regno(16'b0),.dm_acc_wdata(0),
        .test_mode_i(testmode),.lockstep_selftest_i(selftest),.lockstep_err_clr_i(clear_err),
        .lockstep_cmp_en_o(cmp),.lockstep_err_o(err),.lockstep_err_pulse_o(pulse));
    localparam N=508;
    reg [N-1:0] corrupt;
    integer bitno, side, elapsed, latency;
    task tick(input [1:0] expected,input expected_pulse);
        begin
            @(posedge clk); #1;
            if (err!==expected || pulse!==expected_pulse)
                $fatal(1,"D=%0d BP=%0d side=%0d bit=%0d cycle=%0d got %b/%b expected %b/%b",
                       D,BP,side,bitno,elapsed,err,pulse,expected,expected_pulse);
            @(negedge clk);
        end
    endtask
    task recover;
        begin
            tick(2'b10,0);
            clear_err=1;
            tick(2'b01,0);
            clear_err=0;
        end
    endtask
    initial begin
        done=0;
        repeat (5) tick(1,0);
        rst=1;
        repeat (D+2) begin
            tick(1,0);
            if (cmp!==0) $fatal(1,"early enable");
        end
        tick(1,0);
        if (cmp!==1 || $bits(`LS.m_out)!=N) $fatal(1,"enable/width");
        pressure=1;
        repeat (250) tick(1,0);
        pressure=0;
        if (W && pairs<2) $fatal(1,"no dual retire");
        if (commits<10 || stores<2) $fatal(1,"inactive CPU");
        for (side=0; side<2; side=side+1) begin
            latency=side ? 1 : D+1;
            for (bitno=0; bitno<N; bitno=bitno+1) begin
                rst=0;
                repeat (D+4) tick(1,0);
                rst=1;
                repeat (D+4) tick(1,0);
                if (side) corrupt=`LS.s_out;
                else corrupt=`LS.m_out;
                if ($isunknown(corrupt)) $fatal(1,"X on observed vector");
                corrupt[bitno]=~corrupt[bitno];
                if (side) force `LS.s_out=corrupt;
                else force `LS.m_out=corrupt;
                tick(1,0);
                if (side) release `LS.s_out;
                else release `LS.m_out;
                for (elapsed=1; elapsed<latency; elapsed=elapsed+1) tick(1,0);
                if (`LS.diff !== (508'b1<<bitno)) $fatal(1,"wrong mismatch bit");
                clear_err=1;
                tick(2,1);
                tick(2,0);
                clear_err=0;
                if (!`LS.guard_blocked) $fatal(1,"fault cleared without reset");
            end
            $display("INJECT D=%0d BP=%0d W=%0d side=%0d bits=%0d latency=%0d",D,BP,W,side,N,latency);
        end
        rst=0;
        repeat (D+4) tick(1,0);
        rst=1;
        repeat (D+4) tick(1,0);
        for (bitno=0;bitno<N;bitno=bitno+1) begin
            selftest=1;
            #1;
            if (`LS.diff !== (508'b1<<bitno)) $fatal(1,"selftest position");
            tick(2,1);
            selftest=0;
            recover();
        end
        if (`LS.st_idx!==0) $fatal(1,"walk wrap");
        testmode=1; selftest=1;
        tick(1,0);
        if (cmp!==0) $fatal(1,"test mode");
        testmode=0; selftest=0;
        repeat (20) tick(1,0);
        // Inject a single upset after reset, before the first ADDI reads x1.
        // Measure cycles from the first active edge after the upset.
        for (side=0; side<2; side=side+1) begin
            for (bitno=0;bitno<32;bitno=bitno+1) begin
                rst=0;
                repeat (5) tick(1,0);
                rst=1;
                if (side) begin
                    repeat (D) tick(1,0);
                    if (`LS.u_shadow.u_core.u_rf.g_ff.bank[1]!==0) $fatal(1,"shadow reset");
                    `LS.u_shadow.u_core.u_rf.g_ff.bank[1]=32'b1<<bitno;
                end else begin
                    if (dut.u_main.u_core.u_rf.g_ff.bank[1]!==0) $fatal(1,"main reset");
                    dut.u_main.u_core.u_rf.g_ff.bank[1]=32'b1<<bitno;
                end
                elapsed=0;
                while (pulse===0 && elapsed<24) begin
                    @(posedge clk);
                    if (dreq) $fatal(1,"unverified request reached bus");
                    #1;
                    if (pulse===0) elapsed=elapsed+1;
                    @(negedge clk);
                end
                if (pulse!==1 || err!==2 || elapsed>=24) $fatal(1,"undetected x1 upset");
                repeat (12) begin
                    @(posedge clk);
                    if (dreq || err!==2) $fatal(1,"request escaped after fault");
                    @(negedge clk);
                end
                $display("RF D=%0d BP=%0d W=%0d side=%0d bit=%0d latency=%0d",D,BP,W,side,bitno,elapsed);
            end
        end
        rst=0;
        repeat (5) tick(1,0);
        rst=1;
        repeat (64) tick(1,0);
        $display("PASS D=%0d BP=%0d W=%0d selftest=%0d commits=%0d stores=%0d",D,BP,W,N,commits,stores);
        done=1;
    end
endmodule
module tb;
    reg clk=0;
    always #5 clk=~clk;
    wire [8:0] done;
    wire [2:0] guard_done;
    for (genvar j=0;j<3;j=j+1) begin : guards
        guard_test #(.D(j+1)) check_guard(clk,guard_done[j]);
    end
    for (genvar i=0;i<9;i=i+1) begin : g
        lane #(.D(i%3+1),.BP((i/3)%2),.W(i/6)) test(clk,done[i]);
    end
    initial begin
        repeat(35000) @(posedge clk);
        $fatal(1,"timeout");
    end
    initial begin
        wait (&done && &guard_done);
        $display("DV10 PASS");
        $finish;
    end
endmodule
`undef LS
