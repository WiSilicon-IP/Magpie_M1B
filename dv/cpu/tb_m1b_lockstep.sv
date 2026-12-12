// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// tb_m1b_lockstep.sv — core commit trace for the M1A Spike lockstep flow
// -----------------------------------------------------------------------------
// Same contract as dv/cpu/tb/tb_spike_lockstep.v (directed) and
// dv/cpu/regress/random/tb_random_lockstep.v (random, +RANDOM_TB): firmware.hex in,
// dut_commit.trace "idx,pc,instr,rd,wdata" out, stop on illegal / ebreak.
// The trace is written from the core's commit port (no internal probes).
// Memory: 16 KB, both ports req / gnt / rvalid in order.
//   +DGNT_DENY=P   deny a data request with probability P/100 (default 0)
//   +DLAT_MAX=N    extra data-response delay 0..N cycles (default 0)
//   +ILAT_MAX=N    extra fetch-response delay 0..N cycles (default 0)
//   +SEED=S        generator seed;  +WATCHDOG=N cycles;  +WFI_WAKE (as M1A)
// =============================================================================
`timescale 1ns / 1ns
module tb_m1b_lockstep #(parameter integer RF_LATCH = 0, IBUF_LATCH = 0, Y_CARRY_SELECT = 0, PIPELINED_BTB = 0,
    MUL_FAST_WB = 0, IBUF_SPARSE = 0, DBG_PARALLEL = 0, INSTRET_FAST = 0,
    TRIGGER_EARLY = 0, STALL_PARALLEL = 0);
`ifdef M1B_FETCH64
    localparam WIDE = 1;
`else
    localparam WIDE = 0;
`endif
`ifdef M1B_DUAL
    localparam ISSUE = 2;
`else
    localparam ISSUE = 1;
`endif
    wire c1_valid;
    wire [31:0] c1_pc, c1_insn, c1_wdata;
    wire [4:0] c1_rd;
    localparam IW = 32*(1+WIDE);
    reg clk = 1'b0, resetn = 1'b0;
    always #5 clk = ~clk;

    localparam MEM_SIZE = 4096;
    reg [31:0] memory [0:MEM_SIZE-1];
    initial $readmemh("firmware.hex", memory);

    integer seed, dgnt_deny, dlat_max, ilat_max, watchdog_max;
    reg [31:0] rng;
    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 1;
        if (!$value$plusargs("DGNT_DENY=%d", dgnt_deny)) dgnt_deny = 0;
        if (!$value$plusargs("DLAT_MAX=%d", dlat_max)) dlat_max = 0;
        if (!$value$plusargs("ILAT_MAX=%d", ilat_max)) ilat_max = 0;
        if (!$value$plusargs("WATCHDOG=%d", watchdog_max)) watchdog_max = 20000;
        rng = seed;
    end
    function [31:0] rnd(input integer n);   // 0..n
        begin rng = rng * 32'd1664525 + 32'd1013904223; rnd = (n <= 0) ? 0 : (rng >> 8) % (n + 1); end
    endfunction

    // ---- core ----
    wire        i_req, d_req, d_we, c_valid, t_valid, t_stop, core_wfi;
    wire [31:0] i_addr, d_addr, d_wdata, c_pc, c_insn, c_wdata, t_pc, t_cause;
    wire [ 3:0] d_be;
    wire [ 4:0] c_rd;
    reg         i_rvalid = 1'b0, d_rvalid = 1'b0;
    reg [IW-1:0] i_rdata = '0; reg [31:0] d_rdata = 32'h0;
    reg         d_gnt_r;
    reg         wfi_mtip = 1'b0;
    integer     wfi_wait = 0;
    always @(posedge clk) if (resetn && $test$plusargs("WFI_WAKE") && core_wfi) begin
        wfi_wait <= wfi_wait + 1;
        if (wfi_wait == 5) wfi_mtip <= 1'b1;
    end

    core #(.MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
           .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
           .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
           .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
           .ISSUE_WIDTH(ISSUE), .FETCH64(WIDE)) dut (
        .clk(clk), .resetn(resetn),
        .i_req(i_req), .i_addr(i_addr), .i_gnt(resetn), .i_rvalid(i_rvalid), .i_rdata(i_rdata), .i_err('0),
        .d_req(d_req), .d_we(d_we), .d_be(d_be), .d_addr(d_addr), .d_wdata(d_wdata),
        .d_gnt(d_gnt_r), .d_rvalid(d_rvalid), .d_rdata(d_rdata),
        .irq_external_pulse(1'b0), .mtip(wfi_mtip), .msip(1'b0), .meip(1'b0),
        .c1_valid(c1_valid), .c1_pc(c1_pc), .c1_insn(c1_insn), .c1_rd(c1_rd), .c1_wdata(c1_wdata),
        .c_valid(c_valid), .c_pc(c_pc), .c_insn(c_insn), .c_rd(c_rd), .c_wdata(c_wdata),
        .t_valid(t_valid), .t_pc(t_pc), .t_cause(t_cause), .t_stop(t_stop), .core_wfi(core_wfi)
    );

    // ---- data grant (decided per cycle, independent of the request) ----
    always @(negedge clk) d_gnt_r = resetn && ((dgnt_deny == 0) ? 1'b1 : (rnd(99) >= dgnt_deny));

    // ---- in-order response queues: {ready_cycle, data} ----
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    reg [IW-1:0] iq_data [0:15]; integer iq_t [0:15]; integer iq_h = 0, iq_n = 0;
    reg [31:0] dq_data [0:15]; integer dq_t [0:15]; integer dq_h = 0, dq_n = 0;
    integer k, last_i_t = 0, last_d_t = 0;
    // A request accepted at a clock edge is answered from that edge on (rvalid in the
    // next cycle = 1-cycle synchronous memory), plus the optional random delay.
    always @(posedge clk) begin
        if (resetn && i_req) begin
            k = (iq_h + iq_n) % 16;
            iq_data[k] = {memory[i_addr[13:2]+12'd1],memory[i_addr[13:2]]};
            last_i_t = ((cyc + rnd(ilat_max)) > last_i_t) ? (cyc + rnd(ilat_max)) : last_i_t + 1;
            iq_t[k] = last_i_t; iq_n = iq_n + 1;
        end
        if (resetn && d_req && d_gnt_r) begin
            k = (dq_h + dq_n) % 16;
            dq_data[k] = memory[d_addr[13:2]];
            if (d_we) begin
                if (d_be[0]) memory[d_addr[13:2]][ 7: 0] = d_wdata[ 7: 0];
                if (d_be[1]) memory[d_addr[13:2]][15: 8] = d_wdata[15: 8];
                if (d_be[2]) memory[d_addr[13:2]][23:16] = d_wdata[23:16];
                if (d_be[3]) memory[d_addr[13:2]][31:24] = d_wdata[31:24];
            end
            last_d_t = ((cyc + rnd(dlat_max)) > last_d_t) ? (cyc + rnd(dlat_max)) : last_d_t + 1;
            dq_t[k] = last_d_t; dq_n = dq_n + 1;
        end
        i_rvalid <= 1'b0; d_rvalid <= 1'b0;
        if (iq_n > 0 && iq_t[iq_h] <= cyc) begin
            i_rvalid <= 1'b1; i_rdata <= iq_data[iq_h]; iq_h = (iq_h + 1) % 16; iq_n = iq_n - 1;
        end
        if (dq_n > 0 && dq_t[dq_h] <= cyc) begin
            d_rvalid <= 1'b1; d_rdata <= dq_data[dq_h]; dq_h = (dq_h + 1) % 16; dq_n = dq_n - 1;
        end
    end

    // +TRACE_IF: print the first fetch / commit cycles
    always @(posedge clk) if ($test$plusargs("TRACE_IF") && cyc < 40)
        $display("cyc=%0d rst=%b ireq=%b iaddr=%08x | irv=%b irdata=%08x | fd_v=%b fd_pc=%08x fd_instr=%08x take=%b | x_v=%b x_pc=%08x | c=%b %08x",
                 cyc, resetn, i_req, i_addr, i_rvalid, i_rdata, dut.fd_valid, dut.fd_pc, dut.fd_instr, dut.fd_take,
                 dut.x_valid, dut.x_pc, c_valid, c_pc);

    // ---- commit trace ----
    integer trace_fd, commit_count = 0, watchdog = 0;
    initial begin
        trace_fd = $fopen("dut_commit.trace", "w");
        if (trace_fd == 0) begin $display("FAIL: could not open dut_commit.trace"); $fatal(1); end
        $fdisplay(trace_fd, "idx,pc,instr,rd,wdata");
        $display("M1B_CORE ISSUE_WIDTH=%0d", dut.ISSUE_WIDTH);
    end
    always @(posedge clk) if (resetn) begin
        watchdog <= watchdog + 1;
        if (watchdog > watchdog_max) begin $display("FAIL: watchdog timeout"); $fatal(1); end
        if (c_valid) begin
            $fdisplay(trace_fd, "%0d,%08x,%08x,%0d,%08x", commit_count, c_pc, c_insn, c_rd, c_wdata);
            if (c1_valid)
                $fdisplay(trace_fd, "%0d,%08x,%08x,%0d,%08x", commit_count+1, c1_pc, c1_insn, c1_rd, c1_wdata);
            commit_count <= commit_count + (c1_valid ? 2 : 1);
        end
        if (t_stop) begin
            $display("[%0t ns] stop on illegal/ebreak pc=%08x commits=%0d", $time, t_pc,
                     commit_count + (c1_valid ? 2 : c_valid ? 1 : 0));
            if (commit_count + (c1_valid ? 2 : c_valid ? 1 : 0) < 8) begin $display("FAIL: too few commits before ebreak"); $fatal(1); end
            $fclose(trace_fd);
            if ($test$plusargs("RANDOM_TB"))
                $display("PASS: random DUT trace wrote %0d commits before ebreak", commit_count + (c1_valid ? 2 : c_valid ? 1 : 0));
            else
                $display("PASS: DUT commit trace wrote %0d commits before ebreak", commit_count + (c1_valid ? 2 : c_valid ? 1 : 0));
            $finish;
        end
    end

    // release reset away from the active edge (no race with the port sampling)
    initial begin repeat (6) @(negedge clk); resetn = 1'b1; end
endmodule
