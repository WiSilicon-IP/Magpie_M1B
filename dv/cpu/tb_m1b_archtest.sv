// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// tb_m1b_archtest.sv — riscv-arch-test signature bench for core
// -----------------------------------------------------------------------------
// Same contract as dv/cpu/regress/arch/tb_archtest.v (arch/run_archtest.py):
//   +HEX +SIGNATURE +MAX_CYCLES +STOP_ADDR +SIG_BEGIN +SIG_END
// Memory 2 MB at ELF_BASE 0x1000, both ports req / gnt / rvalid in order (1-cycle).
// The signature is dumped when the store to STOP_ADDR is accepted (all earlier stores were
// accepted before it: stores are performed in order at acceptance).
// =============================================================================
`timescale 1ns / 1ns
module tb_m1b_archtest #(parameter integer RF_LATCH = 0, IBUF_LATCH = 0, Y_CARRY_SELECT = 0, PIPELINED_BTB = 0,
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

    localparam MEM_WORDS = 524288;
    localparam [31:0] ELF_BASE = 32'h0000_1000;
    reg [31:0] memory [0:MEM_WORDS-1];
    function [18:0] widx(input [31:0] a);
        reg [31:0] o;
        begin o = (a >= ELF_BASE) ? (a - ELF_BASE) : a; widx = o[20:2]; end
    endfunction

    reg [4095:0] firmware_hex, signature_path;
    integer max_cycles, i, sig_fd;
    reg [31:0] stop_addr, sig_begin, sig_end;

    wire        i_req, d_req, d_we, c_valid, t_valid, t_stop, core_wfi;
    wire [31:0] i_addr, d_addr, d_wdata, c_pc, c_insn, c_wdata, t_pc, t_cause;
    wire [ 3:0] d_be;
    wire [ 4:0] c_rd;
    reg         i_rvalid = 1'b0, d_rvalid = 1'b0;
    reg [IW-1:0] i_rdata = '0; reg [31:0] d_rdata = 32'h0;

    core #(.MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
           .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
           .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
           .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
           .ISSUE_WIDTH(ISSUE), .FETCH64(WIDE), .RESET_PC(ELF_BASE)) dut (
        .clk(clk), .resetn(resetn),
        .i_req(i_req), .i_addr(i_addr), .i_gnt(resetn), .i_rvalid(i_rvalid), .i_rdata(i_rdata), .i_err('0),
        .d_req(d_req), .d_we(d_we), .d_be(d_be), .d_addr(d_addr), .d_wdata(d_wdata),
        .d_gnt(resetn), .d_rvalid(d_rvalid), .d_rdata(d_rdata),
        .irq_external_pulse(1'b0), .mtip(1'b0), .msip(1'b0), .meip(1'b0),
        .c1_valid(c1_valid), .c1_pc(c1_pc), .c1_insn(c1_insn), .c1_rd(c1_rd), .c1_wdata(c1_wdata),
        .c_valid(c_valid), .c_pc(c_pc), .c_insn(c_insn), .c_rd(c_rd), .c_wdata(c_wdata),
        .t_valid(t_valid), .t_pc(t_pc), .t_cause(t_cause), .t_stop(t_stop), .core_wfi(core_wfi)
    );

    // 1-cycle synchronous memory, both ports always granted
    always @(posedge clk) begin
        i_rvalid <= resetn && i_req;
        if (resetn && i_req) i_rdata <= {memory[widx(i_addr+4)],memory[widx(i_addr)]};
        d_rvalid <= resetn && d_req;
        if (resetn && d_req) begin
            d_rdata <= memory[widx(d_addr)];
            if (d_we) begin
                if (d_be[0]) memory[widx(d_addr)][ 7: 0] <= d_wdata[ 7: 0];
                if (d_be[1]) memory[widx(d_addr)][15: 8] <= d_wdata[15: 8];
                if (d_be[2]) memory[widx(d_addr)][23:16] <= d_wdata[23:16];
                if (d_be[3]) memory[widx(d_addr)][31:24] <= d_wdata[31:24];
            end
        end
    end

    task dump_signature;
        integer addr;
        begin
            sig_fd = $fopen(signature_path, "w");
            if (sig_fd == 0) begin $display("FAIL: could not open signature %0s", signature_path); $fatal(1); end
            for (addr = sig_begin; addr < sig_end; addr = addr + 4) $fdisplay(sig_fd, "%08x", memory[widx(addr)]);
            $fclose(sig_fd);
        end
    endtask

    integer cyc = 0;
    initial begin
        if (!$value$plusargs("HEX=%s", firmware_hex)) firmware_hex = "firmware.hex";
        if (!$value$plusargs("SIGNATURE=%s", signature_path)) signature_path = "dut.signature";
        if (!$value$plusargs("MAX_CYCLES=%d", max_cycles)) max_cycles = 5000000;
        if (!$value$plusargs("STOP_ADDR=%h", stop_addr)) stop_addr = 32'hffff_ffff;
        if (!$value$plusargs("SIG_BEGIN=%h", sig_begin)) sig_begin = 32'h0;
        if (!$value$plusargs("SIG_END=%h", sig_end)) sig_end = 32'h0;
        for (i = 0; i < MEM_WORDS; i = i + 1) memory[i] = 32'h0;
        $readmemh(firmware_hex, memory);
        $display("M1B_CORE ISSUE_WIDTH=%0d", dut.ISSUE_WIDTH);
    end
    always @(posedge clk) if (resetn) begin
        cyc <= cyc + 1;
        if (cyc > max_cycles) begin $display("FAIL: watchdog timeout pc=%08x", dut.x_pc); $fatal(1); end
        // the stop store is accepted at this edge; memory writes of this edge are not yet visible,
        // but the stop store itself is outside the signature
        if (d_req && d_we && d_addr == stop_addr && d_wdata != 32'h0) begin
            #1 dump_signature();
            $display("PASS: arch-test signature dumped");
            $finish;
        end
    end

    initial begin repeat (6) @(negedge clk); resetn = 1'b1; end
endmodule
