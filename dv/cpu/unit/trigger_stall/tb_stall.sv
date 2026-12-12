// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
`include "def.vh"
// Compare the original and candidate cores on the same stalled buses.
module tb_stall #(parameter integer EARLY=1, PARALLEL=1, LATCH=1, SCENARIO=0);
    bit clk, resetn, running, resume_req, we, iv;
    bit [15:0] regno;
    bit [31:0] wdata;
    bit [63:0] instr;
    wire [1:0] req, dreq, store, halted, trap, commit, adv;
    wire [31:0] pc[0:1], addr[0:1], rval[0:1], epc[0:1], cause[0:1], payload[0:1];
    wire [2:0] status[0:1];
    int waits, response, transactions, stalls;
    wire interrupt = SCENARIO==1 && g[0].dut.x_valid && g[0].dut.x_pc==4;
    wire grant=waits==3;
    for (genvar i=0;i<2;i++) begin : g
        core #(.DEBUG_EN(1),.FETCH64(1),.ISSUE_WIDTH(2),.BUS_ERR_EN(1),.RV32A(1),
               .RF_LATCH(LATCH),.IBUF_LATCH(LATCH),.Y_CARRY_SELECT(1),.PIPELINED_BTB(1),
               .MUL_FAST_WB(1),.IBUF_SPARSE(1),.DBG_PARALLEL(1),.INSTRET_FAST(1),
               .TRIGGER_EARLY(i*EARLY),.STALL_PARALLEL(i*PARALLEL)) dut(
            .clk(clk),.resetn(resetn),.reset_pc(0),.i_req(req[i]),.i_addr(pc[i]),
            .i_gnt(1'b1),.i_rvalid(iv),.i_rdata(instr),.i_err(2'b0),
            .d_req(dreq[i]),.d_we(store[i]),.d_addr(addr[i]),.d_wdata(payload[i]),
            .d_gnt(grant),.d_rvalid(response==1),.d_rdata(32'h12345678),.d_err(SCENARIO==2 && response==1),
            .irq_external_pulse(1'b0),.mtip(1'b0),.msip(1'b0),.meip(interrupt),.nmi_i(1'b0),
            .dm_halt_req(!running && !halted[i]),.dm_resume_req(resume_req),
            .dm_hart_halted(halted[i]),.dm_acc_en(halted[i] && !resume_req),
            .dm_acc_write(we),.dm_acc_regno(regno),.dm_acc_wdata(wdata),.dm_acc_rdata(rval[i]),
            .bp_ext_taken_i(1'b0),.bp_ext_target_i(0),.bp_ext_slot_i(1'b0),.bp_ext_len32_i(1'b0),
            .dbg_state(status[i]),.t_valid(trap[i]),.t_pc(epc[i]),.t_cause(cause[i]),.c_valid(commit[i]));
        assign adv[i]=dut.x_adv;
    end
    always @(posedge clk) begin
        iv<=req[0] && resetn;
        // x1=-4. Load at 0, store at 4, load at 0 again. Then x1=8,
        // load at 4 (store-only trigger), and a misaligned load at 5.
        case (pc[0])
            0: instr<=64'h0040a103_ffc00093;
            8: instr<=64'h0040a183_0020a423;
            16: instr<=64'hffc0a203_00800093;
            24: instr<=64'h00000013_ffd0a283;
            default: instr<=64'h00000013_00000013;
        endcase
        if (!running) instr<=64'h00000013_00000013;
        if (resetn) begin
            if ({req[0],dreq[0],halted[0],trap[0],commit[0],adv[0],status[0]} !==
                {req[1],dreq[1],halted[1],trap[1],commit[1],adv[1],status[1]})
                $fatal(1,"control mismatch");
            if (req[0] && pc[0]!==pc[1]) $fatal(1,"fetch PC");
            if (status[0][2]) stalls<=stalls+1;
            if (response>0) response<=response-1;
            if (waits!=0 && !dreq[0]) $fatal(1,"dropped request");
            if (dreq[0]) begin
                if (!running || transactions>=4 || addr[0]!==addr[1] || store[0]!==store[1] ||
                    addr[0] !== (transactions[0] ? 32'd4 : 32'd0) ||
                    store[0] !== (transactions==1)) $fatal(1,"bad bus request %d",transactions);
                if (store[0] && (payload[0]!==32'h12345678 || payload[0]!==payload[1]))
                    $fatal(1,"store bypass");
                if (grant) begin
                    waits<=0; response<=4; transactions<=transactions+1;
                end else waits<=waits+1;
            end
        end
    end
    task automatic tick;
        #4 clk=1; #4 clk=0; #1;
    endtask
    task automatic put(input [15:0] a,input [31:0] d);
        regno=a; wdata=d; we=1; tick(); we=0;
    endtask
    task automatic restart;
        resume_req=1; tick(); resume_req=0;
    endtask
    task automatic check_stop(input int expected_pc, count);
        repeat (100) begin
            tick();
            if (trap!=0) $fatal(1,"early trap at %h",epc[0]);
            if (halted==3) begin
                regno=`CSR_DPC; #1;
                if (rval[0]!==expected_pc || rval[1]!==expected_pc || transactions!=count || waits!=0)
                    $fatal(1,"stop pc=%h expected=%h requests=%d",rval[1],expected_pc,transactions);
                regno=`CSR_DCSR; #1;
                if (rval[0][8:6]!==3'd2 || rval[1][8:6]!==3'd2) $fatal(1,"cause");
                disable check_stop;
            end
        end
        $fatal(1,"missing trigger %d",expected_pc);
    endtask
    task automatic check_fault(input [31:0] code,input int count);
        repeat (80) begin
            tick();
            if (halted!=0) $fatal(1,"debug beat older fault or IRQ");
            if (trap==3) begin
                if (epc[0]!==4 || epc[1]!==4 || cause[0]!==code || cause[1]!==code ||
                    transactions!=count || waits!=0) $fatal(1,"priority failure %h %h",epc[0],cause[0]);
                if (SCENARIO==1 && (!g[0].dut.trig_m_hit || !g[1].dut.trig_m_hit))
                    $fatal(1,"missing simultaneous trigger");
                $display("PASS priority scenario=%0d cause=%h latch=%0d",SCENARIO,code,LATCH);
                $finish;
            end
        end
        $fatal(1,"missing fault");
    endtask
    initial begin
        repeat(4) tick();
        resetn=1; repeat(20) tick();
        if (halted!==3) $fatal(1,"halt");
        put(`CSR_TSELECT,2); put(`CSR_TDATA2,0); put(`CSR_TDATA1,32'h60031041);
        put(`CSR_TSELECT,3); put(`CSR_TDATA2,4); put(`CSR_TDATA1,32'h60031042);
        if (SCENARIO==1) begin
            put(`CSR_MIE,32'h800); put(`CSR_MSTATUS,8);
        end
        put(`CSR_DPC,0); running=1;
        if (SCENARIO==1) begin
            restart(); check_fault(`MCAUSE_EXT_IRQ,0);
        end
        restart(); check_stop(4,0);
        if (SCENARIO==2) begin
            restart(); check_fault(5,1);
        end
        restart(); check_stop(8,1);
        restart(); check_stop(12,2);
        restart();
        repeat (100) begin
            tick();
            if (halted!=0) $fatal(1,"unexpected stop");
            if (trap==3) begin
                if (epc[0]!==24 || epc[1]!==24 || cause[0]!==4 || cause[1]!==4 ||
                    transactions!=4 || stalls<12) $fatal(1,"trap %h %h",epc[0],cause[0]);
                $display("PASS early=%0d parallel=%0d latch=%0d triggers=3 requests=4 stalls=%0d",
                         EARLY,PARALLEL,LATCH,stalls);
                $finish;
            end
        end
        $fatal(1,"missing misalignment");
    end
endmodule
