// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
`timescale 1ns / 1ns

module tb_random_lockstep;
    reg         clk = 1'b0;
    reg         resetn = 1'b0;
    wire        dbg_dummy_halted;
    wire        dbg_dummy_mode;
    wire [31:0] dbg_dummy_acc_rdata;
    wire        dbg_dummy_acc_err;
    wire        trap;
    reg mem_stall = 0;
    reg dlat_pending = 0;
    // D-port latency state is declared before the memory model for VCS.
    integer dlat_min, dlat_max, dlat_seed, dlat_unused;
    integer dlat_left = 0;
    reg [31:0] dlat_rng;
    integer dlat_mode = 0, dlat_post_l, dlat_left_post = 0, dlat_post_cycles = 0;
    reg dlat_busy = 1'b0;
    reg [11:0] dlat_idx;
    wire [31:0] i_mem_addr;
    wire        i_mem_en;
    reg  [31:0] i_mem_rdata;
    wire        d_mem_valid;
    wire [31:0] d_mem_addr;
    wire [31:0] d_mem_wdata;
    wire [ 3:0] d_mem_wstrb;
    reg  [31:0] d_mem_rdata;
    wire [31:0] dbg_pc;
    wire [31:0] dbg_instr;
    wire [ 2:0] dbg_state;

    localparam MEM_SIZE = 4096;
    reg [31:0] memory [0:MEM_SIZE-1];
    initial $readmemh("firmware.hex", memory);

    wire [11:0] i_word_idx = i_mem_addr[13:2];
    wire [11:0] d_word_idx = d_mem_addr[13:2];

    core dut (
        .clk                (clk),
        .resetn             (resetn),
        .trap               (trap),
        .mem_stall          (mem_stall),
        .i_mem_addr         (i_mem_addr),
        .i_mem_en           (i_mem_en),
        .i_mem_rdata        (i_mem_rdata),
        .d_mem_valid        (d_mem_valid),
        .d_mem_addr         (d_mem_addr),
        .d_mem_wdata        (d_mem_wdata),
        .d_mem_wstrb        (d_mem_wstrb),
        .d_mem_rdata        (mem_stall && dlat_pending ? 32'h0 : d_mem_rdata),
        .irq_external_pulse (1'b0),
        .mtip               (1'b0),
        .msip               (1'b0),
        .meip               (1'b0),
        .dm_halt_req        (1'b0),
        .dm_resume_req      (1'b0),
        .dm_hart_halted     (dbg_dummy_halted),
        .debug_mode_o       (dbg_dummy_mode),
        .dm_acc_en          (1'b0),
        .dm_acc_write       (1'b0),
        .dm_acc_regno       (16'h0),
        .dm_acc_wdata       (32'h0),
        .dm_acc_rdata       (dbg_dummy_acc_rdata),
        .dm_acc_err         (dbg_dummy_acc_err),
        .dbg_pc             (dbg_pc),
        .dbg_instr          (dbg_instr),
        .dbg_state          (dbg_state)
    );

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (i_mem_en) i_mem_rdata <= memory[i_word_idx];

        // DLAT_MODE=1 (post-issue, cpu_m1b_top wrapper timing, same model as tb_riscvdv_irq.v): the access is
        // accepted at issue, then mem_stall is held for L cycles while d_mem_rdata keeps its old value; the
        // read data appears on the last busy edge. Writes are performed at issue.
        if (dlat_busy) begin
            if (dlat_left_post <= 1) begin
                d_mem_rdata <= memory[dlat_idx];
                dlat_busy   <= 1'b0;
            end
            dlat_left_post <= dlat_left_post - 1;
        end
        if (d_mem_valid && !mem_stall) begin
            dlat_post_l = 0;
            if (dlat_mode == 1 && dlat_max > 0) begin
                dlat_rng = dlat_rng * 32'd1664525 + 32'd1013904223;
                dlat_post_l = dlat_min + (dlat_rng % (dlat_max - dlat_min + 1));
            end
            if (dlat_post_l == 0) d_mem_rdata <= memory[d_word_idx];
            else begin
                dlat_busy <= 1'b1; dlat_left_post <= dlat_post_l; dlat_idx <= d_word_idx;
                dlat_post_cycles = dlat_post_cycles + dlat_post_l;
            end
            if (|d_mem_wstrb) begin
                if (d_mem_wstrb[0]) memory[d_word_idx][ 7: 0] <= d_mem_wdata[ 7: 0];
                if (d_mem_wstrb[1]) memory[d_word_idx][15: 8] <= d_mem_wdata[15: 8];
                if (d_mem_wstrb[2]) memory[d_word_idx][23:16] <= d_mem_wdata[23:16];
                if (d_mem_wstrb[3]) memory[d_word_idx][31:24] <= d_mem_wdata[31:24];
            end
        end
    end

    integer trace_fd;
    integer commit_count;
    integer watchdog;
    reg [31:0] commit_instr;

    function [31:0] instr_at_pc;
        input [31:0] pc;
        reg [31:0] word0;
        reg [31:0] word1;
        reg [15:0] half0;
        begin
            word0 = memory[pc[13:2]];
            if (pc[1]) begin
                half0 = word0[31:16];
                if (half0[1:0] == 2'b11) begin
                    word1 = memory[pc[13:2] + 12'd1];
                    instr_at_pc = {word1[15:0], half0};
                end else begin
                    instr_at_pc = {16'h0, half0};
                end
            end else begin
                half0 = word0[15:0];
                if (half0[1:0] == 2'b11)
                    instr_at_pc = word0;
                else
                    instr_at_pc = {16'h0, half0};
            end
        end
    endfunction


    // During a waited transfer the read bus is invalid; restore the last
    // accepted response on release. The stalled core must not sample it.
    // Independent deterministic access-latency PRNG; IRQ randomness is unaffected.
    initial begin
        if (!$value$plusargs("DLAT_MODE=%d", dlat_mode)) dlat_mode = 0;
        if (!$value$plusargs("DLAT_MIN=%d", dlat_min)) dlat_min = 0;
        if (!$value$plusargs("DLAT_MAX=%d", dlat_max)) dlat_max = 0;
        if (!$value$plusargs("SEED=%d", dlat_seed)) dlat_seed = 1;
        if (dlat_min < 0 || dlat_max < dlat_min)
            $fatal(1, "invalid DLAT range: %0d..%0d", dlat_min, dlat_max);
        dlat_rng = dlat_seed;
    end
    // A request is held until the first unstalled rising edge. Clear the
    // marker there so consecutive accesses (even to the same address) work.
    always @(posedge clk) if (resetn && !mem_stall) dlat_pending <= 0;

    integer cov_load_div_stall = 0, cov_load_mul_stall = 0, cov_load_alu_branch_stall = 0;
    wire cov_load_rs1 = dut.u_forward.wb_fwd_rs1;
    wire cov_load_rs2 = dut.u_forward.wb_fwd_rs2;
    always @(posedge clk) if (resetn && dut.core_mem_stall && dut.if_ex_valid &&
                               dut.ex_wb_is_load && (cov_load_rs1 || cov_load_rs2)) begin
        if (dut.id_is_muldiv && dut.id_md_is_div) cov_load_div_stall = cov_load_div_stall + 1;
        if (dut.id_is_muldiv && !dut.id_md_is_div) cov_load_mul_stall = cov_load_mul_stall + 1;
        if ((dut.if_ex_instr[6:0] == 7'h33 && !dut.id_is_muldiv) ||
            dut.if_ex_instr[6:0] == 7'h13 || dut.id_is_branch)
            if (cov_load_rs1 || (cov_load_rs2 && !dut.id_alu_b_use_imm))
                cov_load_alu_branch_stall = cov_load_alu_branch_stall + 1;
    end
    final $display("STALL_FORWARD_COVER div_rem=%0d mul=%0d alu_branch=%0d dlat_mode=%0d post_wait_cycles=%0d",
                   cov_load_div_stall, cov_load_mul_stall, cov_load_alu_branch_stall, dlat_mode, dlat_post_cycles);

    always @(negedge clk) if (resetn) begin
        mem_stall = 0;
            if (dlat_busy) mem_stall = 1;
            if (dlat_mode == 0 && dlat_left > 0) begin
                dlat_left = dlat_left - 1;
                mem_stall = 1;
            end else if (dlat_mode == 0 && d_mem_valid && !dlat_pending && dlat_max > 0) begin
                dlat_rng = dlat_rng * 32'd1664525 + 32'd1013904223;
                dlat_unused = dlat_min + (dlat_rng % (dlat_max - dlat_min + 1));
                dlat_pending = 1;
                if (dlat_unused > 0) begin
                    dlat_left = dlat_unused - 1;
                    mem_stall = 1;
                end
            end
    end

    initial begin
        trace_fd = $fopen("dut_commit.trace", "w");
        if (trace_fd == 0) begin
            $display("FAIL: could not open dut_commit.trace");
            $fatal(1);
        end
        $fdisplay(trace_fd, "idx,pc,instr,rd,wdata");
        commit_count = 0;
        watchdog = 0;
    end

    always @(posedge clk) begin
        watchdog <= watchdog + 1;
        if (watchdog > 2000) begin
            $display("FAIL: watchdog timeout");
            $fatal(1);
        end

        if (dut.ex_wb_valid_r && dut.ex_wb_illegal_r) begin
            $display("[%0t ns] stop on illegal/ebreak pc=%08x commits=%0d",
                     $time, dut.ex_wb_pc_r, commit_count);
            if (commit_count < 8) begin
                $display("FAIL: too few commits before ebreak");
                $fatal(1);
            end
            $fclose(trace_fd);
            $display("PASS: random DUT trace wrote %0d commits before ebreak", commit_count);
            $finish;
        end else if (dut.wb_instr_retired && !dut.ex_wb_illegal_r) begin
            /* verilator lint_off BLKSEQ */ // reason: TB-only; blocking assign of a per-commit temporary (decoded instruction) inside the clocked trace block, read in the same cycle, never synthesized
            commit_instr = instr_at_pc(dut.ex_wb_pc_r);
            /* verilator lint_on BLKSEQ */
            $fdisplay(trace_fd, "%0d,%08x,%08x,%0d,%08x",
                      commit_count,
                      dut.ex_wb_pc_r,
                      (commit_instr[1:0] != 2'b11) ? {16'h0, commit_instr[15:0]} : commit_instr,
                      (dut.rfu_we && dut.rfu_wr_idx != 5'd0) ? dut.rfu_wr_idx : 5'd0,
                      (dut.rfu_we && dut.rfu_wr_idx != 5'd0) ? dut.rfu_wr_data : 32'h0);
            commit_count <= commit_count + 1;
        end
    end

    initial begin
        $dumpfile("wave.vcd");
        $dumpvars(0, clk, resetn, trap, commit_count,
                     i_mem_addr, i_mem_en, i_mem_rdata,
                     d_mem_valid, d_mem_addr, d_mem_wdata, d_mem_wstrb,
                     dbg_pc, dbg_instr, dbg_state);

        repeat (6) @(posedge clk);
        resetn = 1'b1;
    end
endmodule
