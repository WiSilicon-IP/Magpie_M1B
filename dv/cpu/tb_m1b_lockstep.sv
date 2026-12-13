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

`ifdef M1B_RISCV_DV
    localparam MEM_SIZE = 65536;
    localparam BASE = 32'h1000;
    localparam HI = 17;
    integer j;
    reg [31:0] tohost, stop_pc;
    reg host_seen = 0;
`else
    localparam MEM_SIZE = 4096;
    localparam BASE = 0;
    localparam HI = 13;
`endif
    reg [31:0] memory [0:MEM_SIZE-1];
`ifdef M1B_RISCV_DV
`ifndef M1B_BATCH
    initial begin
        if (!$value$plusargs("TOHOST=%h", tohost) || !$value$plusargs("STOP_PC=%h", stop_pc))
            $fatal(1, "missing completion symbols");
        for (j=0; j<MEM_SIZE; j=j+1) memory[j] = 0;
        $readmemh("firmware.hex", memory);
    end
`endif
`else
    initial $readmemh("firmware.hex", memory);
`endif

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

    integer commit_count = 0;
    wire [31:0] i_offset = i_addr - BASE;
    wire [31:0] d_offset = d_addr - BASE;
`ifdef M1B_PAIR_DCLS
    `define M1B_MAIN dut.u_main.u_core
`else
    `define M1B_MAIN dut
`endif
`ifdef M1B_EVENTS
    `include "events.svh"
`endif
`ifdef M1B_FAULT78
    `include "fault78.svh"
`endif
`ifdef M1B_PAIR_DCLS
    wire [1:0] rails;
    cpu_m1b_dcls_top #(.LOCKSTEP(1), .LOCKSTEP_OFFSET(2), .RESET_PC(BASE),
           .RV32A(1), .NMI_EN(1), .BUS_ERR_EN(1), .PMP_ENTRIES(8),
           .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
           .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
           .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
           .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
           .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
           .ISSUE_WIDTH(ISSUE), .FETCH64(WIDE)) dut (
        .clk(clk), .clk_free(clk), .shadow_clk(clk), .clk_en(1'b1),
        .resetn(resetn), .reset_pc(BASE), .core_wfi(core_wfi),
        .ibus_req(i_req), .ibus_addr(i_addr), .ibus_gnt(resetn), .ibus_ready(i_rvalid),
        .ibus_rdata(i_rdata), .ibus_err(ierr78), .dbus_err(derr78), .nmi_i(nmi78),
        .dbus_req(d_req), .dbus_we(d_we), .dbus_wstrb(d_be), .dbus_addr(d_addr),
        .dbus_wdata(d_wdata), .dbus_gnt(d_gnt_r), .dbus_ready(d_rvalid), .dbus_rdata(d_rdata),
        .irq_external_pulse(1'b0), .mtip(irqs[7]), .msip(irqs[3]), .meip(irqs[11]),
        .dm_halt_req(halt_req), .dm_resume_req(resume_req), .dm_hart_halted(halted),
        .dm_acc_en(acc), .dm_acc_write(wr), .dm_acc_regno(regno), .dm_acc_wdata(wdata),
        .dm_acc_rdata(rdata), .dm_acc_err(acc_err), .debug_mode(), .trap(),
        .dbg_pc(), .dbg_instr(), .dbg_state(), .test_mode_i(1'b0),
        .lockstep_selftest_i(1'b0), .lockstep_err_clr_i(1'b0), .lockstep_err_o(rails),
        .shadow_clk_en(), .lockstep_cmp_en_o(), .lockstep_err_pulse_o());
    assign {c_valid,c_pc,c_insn,c_rd,c_wdata,c1_valid,c1_pc,c1_insn,c1_rd,c1_wdata,
            t_valid,t_pc,t_cause} = dut.retire[300:32];
    assign t_stop = `M1B_MAIN.t_stop;
    always @(posedge clk) if (resetn && rails!==2'b01)
        $fatal(1,"unexpected DCLS fault at %h",c_pc);
`else
    core #(.RESET_PC(BASE),
`ifdef M1B_FAULT78
           .RV32A(1), .NMI_EN(1), .BUS_ERR_EN(1),
`endif
`ifdef M1B_BATCH
           .RV32A(1),
`ifdef M1B_BATCH_PMP
           .PMP_ENTRIES(8),
`endif
`endif
`ifdef M1B_EVENTS
           .DEBUG_EN(1), .PMP_ENTRIES(8),
`endif
            .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
           .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
           .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
           .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
           .ISSUE_WIDTH(ISSUE), .FETCH64(WIDE)) dut (
        .clk(clk), .resetn(resetn),
        .i_req(i_req), .i_addr(i_addr), .i_gnt(resetn), .i_rvalid(i_rvalid), .i_rdata(i_rdata),
`ifdef M1B_FAULT78
        .i_err(ierr78), .d_err(derr78), .nmi_i(nmi78),
`else
        .i_err('0),
`endif
        .d_req(d_req), .d_we(d_we), .d_be(d_be), .d_addr(d_addr), .d_wdata(d_wdata),
        .d_gnt(d_gnt_r), .d_rvalid(d_rvalid), .d_rdata(d_rdata),
`ifdef M1B_EVENTS
        .irq_external_pulse(1'b0), .mtip(irqs[7]), .msip(irqs[3]), .meip(irqs[11]),
        .dm_halt_req(halt_req), .dm_resume_req(resume_req), .dm_hart_halted(halted),
        .dm_acc_en(acc), .dm_acc_write(wr), .dm_acc_regno(regno), .dm_acc_wdata(wdata),
        .dm_acc_rdata(rdata), .dm_acc_err(acc_err),
`else
        .irq_external_pulse(1'b0), .mtip(wfi_mtip), .msip(1'b0), .meip(1'b0),
`endif
        .c1_valid(c1_valid), .c1_pc(c1_pc), .c1_insn(c1_insn), .c1_rd(c1_rd), .c1_wdata(c1_wdata),
        .c_valid(c_valid), .c_pc(c_pc), .c_insn(c_insn), .c_rd(c_rd), .c_wdata(c_wdata),
        .t_valid(t_valid), .t_pc(t_pc), .t_cause(t_cause), .t_stop(t_stop), .core_wfi(core_wfi)
    );

`endif
    // ---- data grant (decided per cycle, independent of the request) ----
    always @(negedge clk) d_gnt_r = resetn && ((dgnt_deny == 0) ? 1'b1 : (rnd(99) >= dgnt_deny));

    // ---- in-order response queues: {ready_cycle, data} ----
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    reg [IW-1:0] iq_data [0:15]; integer iq_t [0:15]; integer iq_h = 0, iq_n = 0;
    reg [31:0] dq_data [0:15]; integer dq_t [0:15]; integer dq_h = 0, dq_n = 0;
    integer k, last_i_t = 0, last_d_t = 0;
`ifdef M1B_STRESS
    `include "stress.svh"
`endif
    // A request accepted at a clock edge is answered from that edge on (rvalid in the
    // next cycle = 1-cycle synchronous memory), plus the optional random delay.
    always @(posedge clk) begin
        if (resetn && i_req) begin
            k = (iq_h + iq_n) % 16;
`ifdef M1B_FAULT78
            iq_err[k] = {i_addr+4==32'h50040,i_addr==32'h50040};
`endif
            iq_data[k] = {memory[(i_offset[HI:2]+1)%MEM_SIZE],memory[i_offset[HI:2]]};
`ifdef M1B_STRESS
            if (iq_n >= 16) $fatal(1, "response queue overflow");
            last_i_t = $max(cyc + rnd(ilat_max), last_i_t + 1);
            if (last_i_t-cyc > fetch_max) fetch_max = last_i_t-cyc;
`else
            last_i_t = ((cyc + rnd(ilat_max)) > last_i_t) ? (cyc + rnd(ilat_max)) : last_i_t + 1;
`endif
            iq_t[k] = last_i_t; iq_n = iq_n + 1;
        end
        if (resetn && d_req && d_gnt_r) begin
            k = (dq_h + dq_n) % 16;
`ifdef M1B_FAULT78
            dq_err[k] = bad_data;
`endif
            dq_data[k] = memory[d_offset[HI:2]];
`ifdef M1B_FAULT78
            if (d_we && !bad_data) begin
`else
            if (d_we) begin
`endif
                if (d_be[0]) memory[d_offset[HI:2]][ 7: 0] = d_wdata[ 7: 0];
                if (d_be[1]) memory[d_offset[HI:2]][15: 8] = d_wdata[15: 8];
                if (d_be[2]) memory[d_offset[HI:2]][23:16] = d_wdata[23:16];
                if (d_be[3]) memory[d_offset[HI:2]][31:24] = d_wdata[31:24];
            end
`ifdef M1B_STRESS
            if (dq_n >= 16) $fatal(1, "response queue overflow");
            last_d_t = $max(cyc + rnd(dlat_max), last_d_t + 1);
            if (last_d_t-cyc > data_max) data_max = last_d_t-cyc;
`else
            last_d_t = ((cyc + rnd(dlat_max)) > last_d_t) ? (cyc + rnd(dlat_max)) : last_d_t + 1;
`endif
`ifdef M1B_FAULT78
            if (bad_data && d_addr[3]==0)
                last_d_t = $max(last_d_t,cyc+(d_addr[2] ? 33 : 9));
`endif
            dq_t[k] = last_d_t; dq_n = dq_n + 1;
        end
`ifdef M1B_FAULT78
        ierr78 <= 0; derr78 <= 0;
`endif
        i_rvalid <= 1'b0; d_rvalid <= 1'b0;
        if (iq_n > 0 && iq_t[iq_h] <= cyc) begin
`ifdef M1B_FAULT78
            ierr78 <= iq_err[iq_h];
`endif
            i_rvalid <= 1'b1; i_rdata <= iq_data[iq_h]; iq_h = (iq_h + 1) % 16; iq_n = iq_n - 1;
        end
        if (dq_n > 0 && dq_t[dq_h] <= cyc) begin
`ifdef M1B_FAULT78
            derr78 <= dq_err[dq_h];
`endif
            d_rvalid <= 1'b1; d_rdata <= dq_data[dq_h]; dq_h = (dq_h + 1) % 16; dq_n = dq_n - 1;
        end
    end

    // +TRACE_IF: print the first fetch / commit cycles
    always @(posedge clk) if ($test$plusargs("TRACE_IF") && cyc < 40)
        $display("cyc=%0d rst=%b ireq=%b iaddr=%08x | irv=%b irdata=%08x | fd_v=%b fd_pc=%08x fd_instr=%08x take=%b | x_v=%b x_pc=%08x | c=%b %08x",
                 cyc, resetn, i_req, i_addr, i_rvalid, i_rdata, `M1B_MAIN.fd_valid, `M1B_MAIN.fd_pc, `M1B_MAIN.fd_instr, `M1B_MAIN.fd_take,
                 `M1B_MAIN.x_valid, `M1B_MAIN.x_pc, c_valid, c_pc);

    // ---- commit trace ----
    integer trace_fd, watchdog = 0;
`ifdef M1B_BATCH
    `include "batch.svh"
`else
    initial begin
        trace_fd = $fopen("dut_commit.trace", "w");
        if (trace_fd == 0) begin $display("FAIL: could not open dut_commit.trace"); $fatal(1); end
        $fdisplay(trace_fd, "idx,pc,instr,rd,wdata");
        $display("M1B_CORE ISSUE_WIDTH=%0d", `M1B_MAIN.ISSUE_WIDTH);
    end
`endif
    always @(posedge clk) if (resetn) begin
        watchdog <= watchdog + 1;
        if (watchdog > watchdog_max) begin $display("FAIL: watchdog timeout"); $fatal(1); end
        if (c_valid) begin
            $fdisplay(trace_fd, "%0d,%08x,%08x,%0d,%08x", commit_count, c_pc, c_insn, c_rd, c_wdata);
            if (c1_valid)
                $fdisplay(trace_fd, "%0d,%08x,%08x,%0d,%08x", commit_count+1, c1_pc, c1_insn, c1_rd, c1_wdata);
            commit_count <= commit_count + (c1_valid ? 2 : 1);
        end
`ifdef M1B_RISCV_DV
        if (c1_valid && !c_valid) $fatal(1, "orphan secondary retirement");
        if (`M1B_MAIN.pair_take && `M1B_MAIN.raw_pair) $fatal(1, "same-pair RAW");
        if (`M1B_MAIN.fd_take && `M1B_MAIN.fy_valid && !`M1B_MAIN.load_miss) begin
            if (`M1B_MAIN.pair_take) $display("ISSUE %08x", `M1B_MAIN.fd_pc);
            if (`M1B_MAIN.raw_pair && `M1B_MAIN.old_ok && `M1B_MAIN.fy_simple && !`M1B_MAIN.fd_pred_taken)
                $display("RAW %08x", `M1B_MAIN.fd_pc);
        end
        if (c1_valid)
            $display("PAIR %0d %08x %08x", commit_count, c_pc, c1_pc);
        if (c_valid && c_insn == 32'hc0002373)
            $display("CYCLE %0d %0d", commit_count, watchdog);
        if (t_valid)
            $display("TRAP %08x %08x %08x", t_pc, t_cause, `M1B_MAIN.trap_mtval);
        if (d_req && d_gnt_r) begin
`ifdef M1B_BATCH
            if (d_offset >= 8192) $fatal(1,"outside batch RAM");
`endif
`ifdef M1B_FAULT78
            if (!bad_data)
`endif
            if (d_addr < BASE || d_offset >= MEM_SIZE*4) $fatal(1, "data outside RAM");
`ifdef M1B_FAULT78
            if (d_we && !bad_data) begin
`else
            if (d_we) begin
`endif
                $display("STORE %08x %08x %x", d_addr, d_wdata, d_be);
                if (d_addr == tohost && d_wdata != 0) begin
                    if (d_wdata !== 1 || d_be !== 15) $fatal(1, "bad tohost");
                    host_seen <= 1;
                end
            end
        end
        if (c_valid && c_pc == stop_pc) begin
            if (!host_seen) $fatal(1, "no tohost write");
            $display("TOHOST PASS");
            $fclose(trace_fd);
`ifdef M1B_BATCH
            finished <= 1;
`else
            $finish;
`endif
        end
`else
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
`endif
    end

`ifndef M1B_BATCH
    // release reset away from the active edge (no race with the port sampling)
    initial begin repeat (6) @(negedge clk); resetn = 1'b1; end
`endif
`undef M1B_MAIN
endmodule
