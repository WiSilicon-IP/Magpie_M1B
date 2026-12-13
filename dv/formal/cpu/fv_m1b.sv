// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
module fv_m1b #(
    parameter integer FETCH_QDEPTH = 4,
`ifdef CHECK_DUAL
    parameter BUS_ERR_EN = 1, RV32A = 0, DEBUG_EN = 0,
    parameter integer PMP_ENTRIES = 0
`elsif FEATURES_ON
    parameter BUS_ERR_EN = 1, RV32A = 1, DEBUG_EN = 1,
    parameter integer PMP_ENTRIES = 4
`else
    parameter BUS_ERR_EN = 0, RV32A = 0, DEBUG_EN = 0,
    parameter integer PMP_ENTRIES = 0
`endif
) (
    input wire clk,
    input wire i_gnt, i_rvalid,
`ifdef CHECK_DUAL
    input wire [63:0] i_rdata,
    input wire [1:0] i_err,
`else
    input wire [31:0] i_rdata,
    input wire i_err,
`endif
    input wire d_gnt, d_rvalid,
    input wire [31:0] d_rdata,
    input wire irq_external_pulse, mtip, msip, meip,
    input wire d_err,
    input wire dm_halt_req, dm_resume_req, dm_acc_en, dm_acc_write,
    input wire [15:0] dm_acc_regno,
    input wire [31:0] dm_acc_wdata
);
    reg [1:0] reset_pipe = 2'b00;
    always @(posedge clk) reset_pipe <= {reset_pipe[0], 1'b1};
    wire resetn = reset_pipe[1];

    wire i_req, d_req, d_we, c_valid, t_valid;
    wire [31:0] i_addr, d_addr, d_wdata, c_pc, c_insn, t_cause;
    wire [3:0] d_be;
    wire [4:0] c_rd;

    wire dm_hart_halted, dm_acc_err;
    wire [31:0] c_wdata, t_pc;

    core #(
`ifdef CHECK_DUAL
        .ISSUE_WIDTH(2), .FETCH64(1),
`endif
        .FETCH_QDEPTH(FETCH_QDEPTH), .BUS_ERR_EN(BUS_ERR_EN),
                .PMP_ENTRIES(PMP_ENTRIES), .RV32A(RV32A), .DEBUG_EN(DEBUG_EN)) dut (
        .clk(clk), .resetn(resetn),
        .i_req(i_req), .i_addr(i_addr), .i_gnt(i_gnt), .i_rvalid(i_rvalid), .i_rdata(i_rdata),
        .d_req(d_req), .d_addr(d_addr), .d_we(d_we), .d_be(d_be), .d_wdata(d_wdata),
        .d_gnt(d_gnt), .d_rvalid(d_rvalid), .d_rdata(d_rdata),
        .i_err(i_err), .d_err(d_err),
        .irq_external_pulse(irq_external_pulse), .mtip(mtip), .msip(msip), .meip(meip),
        .c_valid(c_valid), .c_pc(c_pc), .c_insn(c_insn), .c_rd(c_rd), .c_wdata(c_wdata),
        .t_valid(t_valid), .t_pc(t_pc), .t_cause(t_cause), .t_stop(), .core_wfi(),
        .dm_halt_req(dm_halt_req), .dm_resume_req(dm_resume_req), .dm_acc_en(dm_acc_en),
        .dm_acc_write(dm_acc_write), .dm_acc_regno(dm_acc_regno), .dm_acc_wdata(dm_acc_wdata),
        .dm_hart_halted(dm_hart_halted), .dm_acc_err(dm_acc_err), .dm_acc_rdata()
    );

    wire i_accept = i_req && i_gnt;
    wire d_accept = d_req && d_gnt;

    // Anonymous FIFO entries. An rvalid consumes the oldest unmatched acceptance.
    // Payloads are free and have no address-dependent constraints. Six bits
    // cover every possible pending count in the 20-step run.
    reg [5:0] i_pending, d_pending;
    always @(posedge clk) begin
        if (!resetn) begin
            i_pending <= 0;
            d_pending <= 0;
        end else begin
            i_pending <= i_pending + i_accept - i_rvalid;
            d_pending <= d_pending + d_accept - d_rvalid;
        end
    end

    always @* begin
        i_response_has_prior_accept: assume (!i_rvalid || (resetn && i_pending != 0));
        d_response_has_prior_accept: assume (!d_rvalid || (resetn && d_pending != 0));
    end

`ifdef CHECK_DUAL
    // Track a younger retirement token across arbitrary W backpressure.
    reg token;
    reg waw_pending;
    reg [4:0] waw_rd;
    reg [31:0] waw_value;
    always @(posedge clk) begin
        if (!resetn) waw_pending <= 0;
        else begin
            waw_pending <= dut.c1_valid && c_rd != 0 && c_rd == dut.c1_rd;
            waw_rd <= dut.c1_rd;
            waw_value <= dut.c1_wdata;
            if (waw_pending)
                dual_waw_result: assert (dut.u_rf.regs[waw_rd] == waw_value);
            if (dut.w_berr) begin
                dual_fault_pc: assert (t_valid && t_pc == dut.w_pc &&
                    t_cause == (dut.w_store ? 7 : 5) && dut.trap_mtval == dut.w_addr);
                dual_fault_kill: assert (!(c_valid || dut.x_adv || dut.y_advance || d_req));
            end
            if (dut.x_trap)
                dual_x_precise: assert (t_valid && t_pc == dut.x_pc &&
                    !dut.x_adv && !dut.y_advance && !d_req);
            dual_raw_block: assert (!(dut.pair_take && dut.raw_pair));
            dual_waw_distinct: cover (dut.c1_valid && c_rd != 0 && c_rd == dut.c1_rd &&
                c_wdata != dut.c1_wdata);
            dual_exception_pair: cover (dut.x_trap && dut.y_valid);
            dual_w_error_pair: cover (dut.w_berr && token && dut.w_store);
        end
    end
    reg [31:0] young_pc, young_raw;
    always @(posedge clk) begin
        if (!resetn) token <= 0;
        else begin
            if (dut.x_adv) begin
                token <= dut.y_valid && !(dut.id_is_branch &&
                         (dut.bypass_eq ? dut.load_taken : dut.br_taken));
                young_pc <= dut.y_pc;
                young_raw <= dut.y_raw;
            end else if (dut.w_done) token <= 0;
            dual_ownership: assert (dut.c1_valid == (token && c_valid));
            if (dut.c1_valid) begin
                dual_order: assert (dut.c1_pc == c_pc + (c_insn[1:0] == 3 ? 4 : 2));
                dual_payload: assert (dut.c1_pc == young_pc && dut.c1_insn == young_raw);
                dual_waw: cover (c_rd != 0 && c_rd == dut.c1_rd);
                dual_control: cover (dut.c1_insn[6:0] == 7'h63);
            end
            dual_error: assert (!dut.w_berr || !(dut.rf_we || dut.wy_write || dut.c1_valid));
            dual_no_raw: assert (!dut.y_valid || !dut.id_rd_we || dut.id_rd == 0 ||
                ((!dut.y_src1 || dut.ys1 != dut.id_rd) && (!dut.y_src2 || dut.ys2 != dut.id_rd)));
            dual_credits: assert (i_pending == dut.g_block.u_fetch.outstanding &&
                i_pending + dut.g_block.u_fetch.available <= FETCH_QDEPTH);
            dual_rollback: cover (dut.w_berr && token);
            dual_stall: cover (token && !dut.w_done);
            dual_cancel: cover (dut.x_adv && dut.y_valid && !dut.y_advance);
        end
    end
`endif

`ifdef CHECK_DATA
    wire w_waits_for_data = dut.w_valid && dut.w_mem;
    wire x_holds_data_request = dut.x_valid && dut.x_mem_issued;
    always @* if (resetn) begin
        data_outstanding: assert (d_pending <= 2);
        data_w_has_request: assert (!w_waits_for_data || d_pending != 0);
        data_request_ownership: assert (d_pending == ({1'b0, w_waits_for_data} +
                                                      {1'b0, x_holds_data_request}));
        data_w_entry_accepted: assert (!(dut.x_adv && dut.x_is_mem) ||
                                        d_accept || x_holds_data_request);
        data_response_owned_by_w: assert (!d_rvalid || w_waits_for_data);
    end
`endif

`ifdef CHECK_OBI
    always @(posedge clk) if (resetn && $past(resetn && d_req && !d_gnt)) begin
`ifdef CHECK_OBI_REQ
        obi_req: assert (d_req);
`endif
`ifdef CHECK_OBI_ADDR
        obi_addr: assert ($stable(d_addr));
`endif
`ifdef CHECK_OBI_WE
        obi_we: assert ($stable(d_we));
`endif
`ifdef CHECK_OBI_BE
        obi_be: assert ($stable(d_be));
`endif
`ifdef CHECK_OBI_WDATA
        // write data only matters for a write (OBI); a read may change it while waiting
        obi_wdata: assert (!d_we || $stable(d_wdata));
`endif
    end
`endif

`ifdef CHECK_FETCH
    always @* if (resetn) begin
        fetch_outstanding: assert (i_pending <= FETCH_QDEPTH);
        fetch_credit: assert (i_pending + {1'b0, dut.g_word.u_fetch.q_cnt} <= FETCH_QDEPTH);
    end
`endif

`ifdef CHECK_CONTROL
    // Follow the X-to-W instruction instance. An older W may commit while X
    // traps, and both instructions can have the same PC and instruction bits.
    reg commit_token;
    reg [31:0] token_pc, token_insn;
    always @(posedge clk) begin
        if (!resetn) begin
            commit_token <= 1'b0;
            token_pc <= 0;
            token_insn <= 0;
        end else if (dut.x_adv) begin
            commit_token <= dut.x_valid && !t_valid;
            token_pc <= dut.x_pc;
            token_insn <= dut.x_raw;
        end else if (c_valid) begin
            commit_token <= 1'b0;
        end
    end

    // Compare against the actual writeback value for either (or both)
    // branch operands. Check that a late miss kills the speculative X slot.
    wire [31:0] eq_a = dut.late_rs1 ? dut.w_wdata : dut.rs1_v;
    wire [31:0] eq_b = dut.late_rs2 ? dut.w_wdata : dut.rs2_v;
    wire [31:0] eq_next = ((eq_a == eq_b) ^ dut.id_br_inv) ? dut.x_pc_imm : dut.x_pc_next;
    always @(posedge clk) if (resetn) begin
        if (dut.x_adv && dut.bypass_eq) begin
            load_branch_wb: assert (dut.rf_we && dut.w_kind == 2'd1);
            load_branch_check: assert (dut.load_miss == (eq_next != dut.pred_next));
        end
        if ($past(resetn && dut.load_miss)) begin
            load_branch_flush: assert (dut.x_redirect && !dut.x_valid);
            load_branch_pc: assert (dut.x_redirect_pc == $past(eq_next));
        end
        if (dut.x_valid && dut.load_store && dut.late_rs1)
            store_address_interlock: assert (dut.x_hz && !d_req);
    end

    wire [1:0] commit_slots = {1'b0, c_valid};
    always @* if (resetn) begin
        rf_no_x0_write: assert (!dut.rf_we || dut.rf_wa != 0);
        commit_single: assert ($onehot0(commit_slots) && (c_valid == dut.w_done));
        commit_no_write_rd: assert (!(c_valid && !dut.rf_we) || c_rd == 0);
        commit_no_trapping_x: assert (!c_valid ||
                                      (commit_token && c_pc == token_pc && c_insn == token_insn));
        mret_target: assert (!(dut.x_valid && dut.id_is_mret && !dut.x_trap &&
                              dut.x_redirect) || dut.x_redirect_pc == dut.mepc_o);
        trap_target: assert (!dut.x_trap ||
                             (dut.x_redirect && dut.x_redirect_pc == dut.mtvec_o));
        x_trap_excludes_advance: assert (!(dut.x_trap && dut.x_adv));
    end
`endif

`ifdef CHECK_FENCE
    always @* if (resetn) begin
        fencei_w_empty: assert (!(dut.x_valid && dut.x_is_fencei && !dut.x_trap &&
                                  dut.x_redirect) || !dut.w_valid);
    end
`endif

`ifdef CHECK_IDLE_RD
    always @* if (resetn)
        no_write_rd_any_cycle: assert (dut.rf_we || c_rd == 0);
`endif

`ifdef CHECK_COVER
    always @* if (resetn) begin
        load_use_stall: cover (dut.x_hz && dut.w_valid && dut.w_kind == 2'd1 &&
                               dut.w_done && !dut.x_adv && !dut.x_trap);
        load_branch_recover: cover (dut.recover_load);
        load_store_forward: cover (dut.load_store && dut.x_adv);
        mispredict_redirect: cover (dut.x_mispred && dut.redir_ctl &&
                                    (dut.id_is_branch || dut.id_is_jal || dut.id_is_jalr));
        synchronous_trap: cover (t_valid && !t_cause[31]);
        interrupt_taken: cover (t_valid && t_cause[31]);
    end
`endif
`include "fv_features.svh"
endmodule
