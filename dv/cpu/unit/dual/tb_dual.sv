// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Precise retirement checks. Sample both slots together before each W edge.
module tb_dual #(parameter integer RF_LATCH = 0, IBUF_LATCH = 0, Y_CARRY_SELECT = 0, PIPELINED_BTB = 0,
    MUL_FAST_WB = 0, IBUF_SPARSE = 0, DBG_PARALLEL = 0, INSTRET_FAST = 0,
    TRIGGER_EARLY = 0, STALL_PARALLEL = 0);
    bit clk, resetn;
    always #1 clk = !clk;
    int test_id, wait_count;
    logic [63:0] words [0:3];
    logic [63:0] data;
    logic [1:0] fault;
    logic valid;
    wire req, dreq, dwe, c0, c1, trap;
    wire [31:0] addr, pc0, pc1, trap_pc, cause, value0, value1;
    wire [4:0] rd0, rd1;
    wire dv = wait_count == 1;
    core #(.MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
           .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
           .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
           .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
           .FETCH64(1), .ISSUE_WIDTH(2), .BUS_ERR_EN(1)) dut (
        .clk(clk), .resetn(resetn), .reset_pc(0),
        .i_req(req), .i_addr(addr), .i_gnt(1'b1), .i_rvalid(valid), .i_rdata(data), .i_err(fault),
        .d_req(dreq), .d_we(dwe), .d_gnt(1'b1), .d_rvalid(dv), .d_rdata(32'd9),
        .d_err(dv && test_id == 4),
        .irq_external_pulse(1'b0), .mtip(1'b0), .msip(1'b0), .meip(1'b0), .nmi_i(1'b0),
        .dm_halt_req(1'b0), .dm_resume_req(1'b0), .dm_acc_en(1'b0), .dm_acc_write(1'b0),
        .dm_acc_regno('0), .dm_acc_wdata('0), .bp_ext_taken_i(1'b0), .bp_ext_target_i('0),
        .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0),
        .c_valid(c0), .c_pc(pc0), .c_rd(rd0), .c_wdata(value0),
        .c1_valid(c1), .c1_pc(pc1), .c1_rd(rd1), .c1_wdata(value1),
        .t_valid(trap), .t_pc(trap_pc), .t_cause(cause));
    always @(posedge clk) begin
        valid <= req && resetn;
        data <= words[addr[4:3]];
        fault <= test_id == 5 && addr == 0 ? 2'b10 : 2'b00;
        if (!resetn) wait_count <= 0;
        else if (dreq) begin
            if (dwe || wait_count != 0) $fatal(1,"unexpected transaction");
            wait_count <= 5;
        end else if (wait_count > 0) wait_count <= wait_count-1;
    end
    task automatic run(input int id, input logic [63:0] a, b,
                       input int expected, pairs, epc, code);
        int count, paired;
        count=0; paired=0;
        test_id=id; resetn=0;
        words[0]=a; words[1]=b; words[2]=64'h00100073_00100073; words[3]=words[2];
        repeat (4) @(negedge clk);
        resetn=1;
        repeat (80) begin
            @(negedge clk);
            if (c1 && (!c0 || pc1 != pc0+4)) $fatal(1,"pair order %0d",id);
            if (c0) count++;
            if (c1) begin count++; paired++; end
            if (id == 0 && pc0 == 0 && c0 &&
                (!c1 || rd0 != 1 || rd1 != 1 || value0 != 1 || value1 != 2))
                $fatal(1,"WAW trace lost");
            if (id == 1 && c0 && pc0 == 0 && c1) $fatal(1,"intra-pair RAW");
            if (id == 2 && c0 && (pc0 == 4 || c1)) $fatal(1,"wrong-path retirement");
            if (id == 4 && c0) $fatal(1,"faulting load retired");
            if (trap) begin
                if (count != expected || paired != pairs || trap_pc !== epc || cause !== code)
                    $fatal(1,"case %0d count %0d pairs %0d epc %h cause %h",id,count,paired,trap_pc,cause);
                @(negedge clk);
                if (dut.u_csr.instret_cnt !== expected) $fatal(1,"instret case %0d",id);
                case (id)
                    0: if (dut.u_rf.regs[1] !== 2 || dut.u_rf.regs[2] !== 3 ||
                           dut.u_rf.regs[3] !== 4) $fatal(1,"youngest forwarding");
                    1: if (dut.u_rf.regs[2] !== 2) $fatal(1,"RAW");
                    2,4,5: if (dut.u_rf.regs[2] !== 0) $fatal(1,"squash");
                    3: if (dut.u_rf.regs[1] !== 9 || dut.u_rf.regs[2] !== 2 ||
                           dut.u_rf.regs[3] !== 11) $fatal(1,"delayed load");
                    6: if (dut.u_rf.regs[2] !== 2) $fatal(1,"branch to fallthrough");
                    7: if (dut.u_rf.regs[3] !== 0) $fatal(1,"younger branch");
                    8: if (dut.u_rf.regs[2] !== 2 || dut.u_rf.regs[0] !== 0) $fatal(1,"x0");
                    default: ;
                endcase
                return;
            end
        end
        $fatal(1,"timeout case %0d",id);
    endtask
    initial begin
        run(0,64'h00200093_00100093,64'h00208193_00108113,4,2,16,3);
        run(1,64'h00108113_00100093,64'h00100073_00100073,2,0,8,3);
        run(2,64'h00200113_00000463,64'h00100073_00100073,1,0,8,3);
        run(3,64'h00200113_00002083,64'h00100073_002081b3,3,1,12,3);
        run(4,64'h00200113_00002083,64'h00100073_002081b3,0,0,0,5);
        run(5,64'h00200113_00100093,64'h00100073_00100073,1,0,4,1);
        run(6,64'h00200113_00000263,64'h00100073_00100073,2,0,8,3);
        run(7,64'h00000463_00100093,64'h00100073_00300193,2,1,12,3);
        run(8,64'h00200113_00100013,64'h00100073_00100073,2,1,8,3);
        $display("PASS 9 dual retirement cases");
        $finish;
    end
endmodule
