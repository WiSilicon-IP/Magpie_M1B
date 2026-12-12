// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Inject faults on each side of a word or block boundary. Use actual CSR
// writes for the locked NA4 PMP case. No peripheral may see an MMIO fetch.
module tb_ifetch #(parameter integer RF_LATCH = 0, IBUF_LATCH = 0, Y_CARRY_SELECT = 0, PIPELINED_BTB = 0,
    MUL_FAST_WB = 0, IBUF_SPARSE = 0, DBG_PARALLEL = 0, INSTRET_FAST = 0,
    TRIGGER_EARLY = 0, STALL_PARALLEL = 0);
    bit clk, resetn;
    always #1 clk = !clk;
    int test_id;
    logic [31:0] start_pc;
    wire req, grant, valid, bus_req, trap, commit, d_req;
    wire [31:0] addr, bus_addr, trap_pc, cause, commit_pc;
    wire [63:0] data;
    wire [1:0] err;
    logic [31:0] word_data, upper;
    logic bus_valid, bus_error;
    int cycles;
    wire bus_gnt = bus_req && cycles[1:0] != 2;
`ifdef M1B_DUAL
    localparam ISSUE = 2;
`else
    localparam ISSUE = 1;
`endif
    core #(.MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
           .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
           .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
           .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
           .ISSUE_WIDTH(ISSUE), .FETCH64(1), .BUS_ERR_EN(1), .PMP_ENTRIES(4), .USE_RESET_PC_PIN(1)) dut (
        .clk(clk), .resetn(resetn), .reset_pc(start_pc),
        .i_req(req), .i_gnt(grant), .i_addr(addr), .i_rvalid(valid), .i_rdata(data), .i_err(err),
        .d_req(d_req), .d_gnt(1'b0), .d_rvalid(1'b0), .d_rdata('0), .d_err(1'b0),
        .irq_external_pulse(1'b0), .mtip(1'b0), .msip(1'b0), .meip(1'b0), .nmi_i(1'b0),
        .dm_halt_req(1'b0), .dm_resume_req(1'b0), .dm_acc_en(1'b0), .dm_acc_write(1'b0),
        .dm_acc_regno('0), .dm_acc_wdata('0), .bp_ext_taken_i(1'b0), .bp_ext_target_i('0),
        .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0),
        .t_valid(trap), .t_pc(trap_pc), .t_cause(cause), .c_valid(commit), .c_pc(commit_pc));
    soc_ifetch64 #(.NATIVE(1), .FLASH_XIP(1)) bridge (
        .clk(clk), .resetn(resetn), .req(req), .gnt(grant), .addr(addr),
        .valid(valid), .data(data), .err(err), .bus_req(bus_req), .bus_addr(bus_addr),
        .bus_gnt(bus_gnt), .bus_valid(bus_valid), .bus_err(bus_error),
        .bus_data(word_data), .rom_hi(upper), .ram_hi(upper));

    always @(posedge clk) begin
        cycles <= resetn ? cycles+1 : 0;
        bus_valid <= resetn && bus_gnt;
        bus_error <= 0;
        if (resetn) begin
            if (d_req || (req && addr[2:0] != 0) || (bus_req && bus_addr[31:24] == 'h10))
                $fatal(1,"unexpected bus access test %0d",test_id);
            if (dut.g_block.u_fetch.outstanding + dut.g_block.u_fetch.available > 4 ||
                dut.g_block.u_fetch.stale > dut.g_block.u_fetch.outstanding)
                $fatal(1,"invalid credits");
            if (bus_gnt) begin
                word_data <= 32'h00010001;
                upper <= 32'h00010001;
                case (test_id)
                    0: bus_error <= bus_addr == 0;
                    1: begin // XIP split instruction at +2
                        word_data <= 32'h00930001;
                        bus_error <= bus_addr == 32'h30000004;
                    end
                    2: begin // +6 residue, next block fails
                        upper <= 32'h00930001;
                        bus_error <= bus_addr == 8;
                    end
                    3: ; // MMIO denial
                    4: case (bus_addr)
                        0: {upper,word_data} <= 64'h3b009073_00500093;
                        8: {upper,word_data} <= 64'h3a009073_09000093;
                        16: {upper,word_data} <= 64'h00010000_00930001;
                        default: ;
                    endcase
                    5: begin // JAL skips an already requested faulty block
                        if (bus_addr == 0) word_data <= 32'h0100006f;
                        bus_error <= bus_addr == 8;
                    end
                    6: bus_error <= bus_addr == 32'h30000000; // skip faulty low word
                    default: ;
                endcase
            end
        end
    end
    task automatic run(input int id, input logic [31:0] pc, epc, tval);
        test_id=id; resetn=0; start_pc=pc;
        repeat (4) @(negedge clk);
        resetn=1;
        repeat (100) begin
            @(negedge clk);
            if (trap) begin
                if (id >= 5 || cause != 1 || trap_pc != epc || dut.trap_mtval != tval)
                    $fatal(1,"test %0d cause %h pc %h mtval %h",id,cause,trap_pc,dut.trap_mtval);
                return;
            end
            if (commit && id >= 5 && commit_pc == epc) return;
        end
        $fatal(1,"test %0d timed out",id);
    endtask
    initial begin
        run(0,0,0,0);
        run(1,'h30000002,'h30000002,'h30000004);
        run(2,6,6,8);
        run(3,'h10000000,'h10000000,'h10000000);
        run(4,0,18,20);
        run(5,0,16,0);
        run(6,'h30000004,'h30000004,0);
        $display("PASS 7 integrated fetch cases");
        $finish;
    end
endmodule
