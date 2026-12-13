// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// core.v — M1B prototype: 3-stage in-order core (optional dual issue)
// -----------------------------------------------------------------------------
//   F  decoupled fetch (fetch.v + bp_fa.v + ras.v, from M1A): a correctly predicted
//      taken branch costs no bubble; RVC is expanded here into the F/X register.
//   X  decode, register read + forwarding, ALU / BMU, branch / jump resolution with
//      an immediate fetch redirect, CSR read-modify-write, load / store request
//      (address computed here, sent to memory in the same cycle), exceptions and
//      interrupts (taken on the instruction in X, which is then not executed).
//   W  memory response (load data, store acknowledge), MUL result, register write,
//      commit report.
// A returning load can feed BEQ/BNE or store data directly. Other load-use
// dependencies and MUL-use interlock for one cycle with single-cycle memory.
//
// Baseline scope (see docs/p2.md): RV32IMC + Zicsr + Zifencei + Zba/Zbb/
// Zbs/Zicond, M-mode traps and interrupts, WFI. Feature parameters add debug mode and
// triggers, PMP, RV32A, bus-error responses, NMI, and the lockstep predictor export /
// import (BP_EXTERNAL, used by cpu_m1b_lockstep.v).
//
// Memory ports (both): req / gnt, then rvalid in order (OBI style).
// =============================================================================
`include "def.vh"

module core #(
    parameter [31:0]  RESET_PC     = 32'h0000_0000,
    parameter integer ISSUE_WIDTH  = 1,          // 2 requires FETCH64
    parameter integer FETCH64 = 0,
    parameter integer BTB_ENTRIES  = 16,
    parameter integer FETCH_QDEPTH = 4,
    parameter         BUS_ERR_EN   = 0,          // 1: bus errors become precise access faults (M1A semantics)
    parameter integer PMP_ENTRIES  = 0,          // 0 / 4 / 8 (M-mode PMP: locked entries are enforced)
    parameter integer PMP_GRANULARITY = 0,
    parameter         RV32A        = 0,          // 1: LR / SC / AMO (M1A semantics, see the RV32A section)
    parameter         DEBUG_EN     = 0,          // 1: debug mode, abstract access, triggers (dm_* ports)
    parameter         NMI_EN       = 0,          // 1: nmi_i is a non-maskable interrupt (HSR-CPU-06, csr.v)
    parameter  [31:0] NMI_CAUSE    = 32'h8000_0010,
    parameter         USE_RESET_PC_PIN = 0,      // 1: start at the reset_pc input instead of RESET_PC
    parameter  [31:0] MIMPID       = 32'h0002_0000,  // M1B P2.0 (v1.x: 0x0001_0300)
    // 1 = lockstep shadow core: the fetch-address prediction comes from bp_ext_* (the main
    // core's bp_pred_*, delayed) and no BTB is built. Every prediction is still verified at
    // execution, so a wrong one costs only a redirect. The RAS stays in each core.
    parameter         BP_EXTERNAL  = 0,
    parameter integer RF_LATCH = 0,
    parameter integer IBUF_LATCH = 0,
    parameter integer Y_CARRY_SELECT = 0,
    parameter integer PIPELINED_BTB = 0,
    parameter integer MUL_FAST_WB = 0,
    parameter integer IBUF_SPARSE = 0,
    parameter integer DBG_PARALLEL = 0,
    parameter integer INSTRET_FAST = 0,
    parameter integer TRIGGER_EARLY = 0,
    parameter integer STALL_PARALLEL = 0
) (
    input             clk,
    input             resetn,
    // instruction port
    output            i_req,
    output     [31:0] i_addr,
    input             i_gnt,
    input             i_rvalid,
    input      [32*(1+FETCH64)-1:0] i_rdata,
    input [FETCH64:0] i_err,       // with i_rvalid
    // data port
    output            d_req,
    output            d_we,
    output     [ 3:0] d_be,
    output     [31:0] d_addr,
    output     [31:0] d_wdata,
    input             d_gnt,
    input             d_rvalid,
    input      [31:0] d_rdata,
    input             d_err,       // with d_rvalid
    // interrupts
    input             irq_external_pulse,
    input             mtip,
    input             msip,
    input             meip,
    // Ordered commit report. c1_valid implies c_valid.
    output            c1_valid,
    output     [31:0] c1_pc, c1_insn, c1_wdata,
    output     [4:0]  c1_rd,
    output            c_valid,
    output     [31:0] c_pc,
    output     [31:0] c_insn,      // raw encoding; a 16-bit instruction in [15:0]
    output     [ 4:0] c_rd,        // 0 when no register is written
    output     [31:0] c_wdata,
    // trap report (the instruction in X traps this cycle)
    output            t_valid,
    output     [31:0] t_pc,
    output     [31:0] t_cause,
    output            t_stop,      // illegal / ebreak (testbench end condition)
    output            core_wfi,
    // debug module interface (DEBUG_EN = 1; inputs ignored otherwise)
    input             dm_halt_req,
    input             dm_resume_req,      // pulse
    output            dm_hart_halted,
    input             dm_acc_en,          // abstract register access, only while halted
    input             dm_acc_write,
    input      [15:0] dm_acc_regno,       // 0x0000-0x0fff CSR, 0x1000-0x101f GPR
    input      [31:0] dm_acc_wdata,
    output     [31:0] dm_acc_rdata,
    output            dm_acc_err,
    // NMI (NMI_EN = 1; ignored otherwise), reset vector pin (USE_RESET_PC_PIN = 1), debug view
    input             nmi_i,
    input      [31:0] reset_pc,
    output     [ 2:0] dbg_state,          // {X stalled, interrupt taken, W valid} (as cpu_m1b_top)
    // fetch-address prediction export (this core's BTB read) / import (BP_EXTERNAL = 1)
    output            bp_pred_taken_o,
    output     [31:0] bp_pred_target_o,
    output            bp_pred_slot_o,
    output            bp_pred_len32_o,
    input             bp_ext_taken_i,
    input      [31:0] bp_ext_target_i,
    input             bp_ext_slot_i,
    input             bp_ext_len32_i,
    output     [31:0] t_mtval
);
    // synopsys translate_off
    initial begin
        if (ISSUE_WIDTH != 1 && !(ISSUE_WIDTH == 2 && FETCH64 == 1))
            $fatal(1,"ISSUE_WIDTH must be 1 or 2 (2 requires FETCH64)");
    end
    // synopsys translate_on

    // =========================================================================
    // X-stage signals used by F (declared early)
    // =========================================================================
    wire        x_adv;           // X retires into W this cycle
    wire        x_trap;          // X traps this cycle (not executed)
    wire        load_miss;       // late BEQ/BNE correction, sampled at the F/X boundary
    reg         recover_load;
    wire        x_redirect;      // X redirects fetch this cycle
    wire [31:0] x_redirect_pc;
    reg         x_valid;
    reg  [31:0] x_pc;
    reg  [31:0] x_instr;         // expanded 32-bit instruction
    reg  [31:0] x_raw;           // raw encoding (16-bit in [15:0])
    reg         x_is16;
    reg         x_ptaken;
    reg  [31:0] x_ptarget;
    reg         x_ferr, x_ferr_hi;       // fetch bus error on this instruction (second half only)
    reg         x_pfault, x_pfault_hi;   // fetch PMP fault on this instruction (second half only)
    wire [32*8-1:0] pmp_addr_flat;
    // debug signals used before the Debug section
    wire        x_dbg_enter, acc_active, acc_gpr, acc_csr_we;
    wire [ 2:0] dbg_cause;
    wire [31:0] dpc_o, acc_gpr_rdata, acc_csr_rdata;
    wire        dcsr_step, dcsr_stepie, dcsr_ebreakm;
    wire [31:0] trig_csr_rdata, trig_dbg_rdata, trig_csr_wdata, trig_dbg_wdata;
    wire [11:0] trig_csr_waddr, trig_dbg_waddr;
    wire        trig_csr_we, trig_dbg_we;
    wire [ 8*8-1:0] pmp_cfg_flat;
    wire [FETCH64:0] i_err_in = (BUS_ERR_EN != 0) ? i_err : '0;
    wire        d_err_in = (BUS_ERR_EN != 0) ? d_err : 1'b0;
    wire        w_berr;                  // the access in W came back with a bus error (trap in W)

    // =========================================================================
    // F: decoupled fetch, fetch-address BTB, RAS
    // =========================================================================
    wire [31:0] fy_pc, fy_raw, fy_target;
    wire fy_valid, fy_short, fy_predict, fy_fault, pair_take;
    wire        fd_valid, fd_is16, fd_err, fd_err_hi, fd_pred_taken, fd_bad_span;
    wire [31:0] fd_pc, fd_instr, fd_pred_target;
    wire [31:2] fd_lookup_word;
    wire        fa_taken, fa_slot, fa_len32;
    wire [31:1] fa_target;
    wire [31:0] ras_top;
    wire        ras_valid;

    // F/X can take the queue head when X is empty or leaving, unless X traps or
    // redirects this cycle (the head is then on the wrong path).
    wire        fx_open  = (!x_valid || x_adv) && !x_trap && !x_redirect;
    wire        fd_if_ok = fx_open && fd_valid;
    wire        fd_take  = fd_if_ok && !fd_bad_span;
`ifdef SYNTHESIS
    wire        fd_is_ret = fd_is16 ? (fd_instr[15:0] == 16'h8082) :
                            ((fd_instr[6:0] == 7'b1100111) && (fd_instr[11:7] == 5'd0) &&
                             (fd_instr[14:12] == 3'b000) && (fd_instr[19:15] == 5'd1));
`else
    wire        fd_is_ret = fd_is16 ? (fd_instr[15:0] === 16'h8082) :
                            ((fd_instr[6:0] === 7'b1100111) && (fd_instr[11:7] === 5'd0) &&
                             (fd_instr[14:12] === 3'b000) && (fd_instr[19:15] === 5'd1));
`endif
    wire        fd_ras_ret   = fd_take && fd_is_ret && ras_valid;
    wire        fd_ras_redir = fd_ras_ret && !(fd_pred_taken && (fd_pred_target == ras_top));
    wire        fd_refetch   = fd_if_ok && fd_bad_span;

    reg         bpu_valid, bpu_len32, bpu_taken;
    wire        fetch_en, fetch_idle;   // WFI: stop new fetches, wait for in-flight ones before clock gating
    reg  [31:1] bpu_pc, bpu_target;

    generate if (FETCH64 == 0) begin : g_word
        assign fy_valid = 0;
        assign fy_short = 0;
        assign fy_predict = 0;
        assign fy_fault = 0;
        assign fy_pc = 0;
        assign fy_raw = 0;
        assign fy_target = 0;
    fetch #(.QDEPTH(FETCH_QDEPTH), .HANDSHAKE(1)) u_fetch (
        .clk                (clk),
        .resetn             (resetn),
        .start_pc           ((USE_RESET_PC_PIN != 0) ? reset_pc : RESET_PC),
        .redirect           (x_redirect),
        .redirect_pc        (x_redirect_pc),
        .if_redirect        (fd_ras_redir || fd_refetch),
        .if_redirect_pc     (fd_refetch ? fd_pc : ras_top),
        .if_redirect_nopred (fd_refetch),
        .fetch_en           (fetch_en),
        .consume            (fd_take),
        .req                (i_req),
        .addr               (i_addr),
        .gnt                (i_gnt),
        .rvalid             (i_rvalid),
        .rdata              (i_rdata),
        .rerr               (i_err_in),
        .lookup_word        (fd_lookup_word),
        .bp_taken           (fa_taken),
        .bp_slot            (fa_slot),
        .bp_len32           (fa_len32),
        .bp_target          (fa_target),
        .out_valid          (fd_valid),
        .out_pc             (fd_pc),
        .out_instr          (fd_instr),
        .out_is16           (fd_is16),
        .out_err            (fd_err),
        .out_err_hi         (fd_err_hi),
        .out_pred_taken     (fd_pred_taken),
        .out_pred_target    (fd_pred_target),
        .out_bad_span       (fd_bad_span),
        .idle               (fetch_idle)
    );

    if (BP_EXTERNAL == 0) begin : g_btb
        bp_fa #(.ENTRIES(BTB_ENTRIES), .TAG_BITS(0)) u_bp_fa (
            .clk        (clk),
            .resetn     (resetn),
            .rd_word    (fd_lookup_word),
            .rd_taken   (fa_taken),
            .rd_slot    (fa_slot),
            .rd_len32   (fa_len32),
            .rd_target  (fa_target),
            .upd_valid  (bpu_valid),
            .upd_pc     (bpu_pc),
            .upd_len32  (bpu_len32),
            .upd_taken  (bpu_taken),
            .upd_target (bpu_target)
        );
        wire _unused_ext = bp_ext_taken_i | (|bp_ext_target_i) | bp_ext_slot_i | bp_ext_len32_i;
    end else begin : g_btb_ext
        assign fa_taken  = bp_ext_taken_i;
        assign fa_slot   = bp_ext_slot_i;
        assign fa_len32  = bp_ext_len32_i;
        assign fa_target = bp_ext_target_i[31:1];
        wire _unused_upd = bpu_valid | bpu_len32 | bpu_taken | (|bpu_pc) | (|bpu_target) |
                           (|fd_lookup_word) | bp_ext_target_i[0];
    end
    end else begin : g_block
        // Two banks, one prediction per word, with the original total budget.
        // Remove PC[2] from the index since it selects the bank.
        reg [31:1] next_pc, tail_target;
        reg tail, no_predict;
        wire restart = x_redirect || fd_refetch || fd_ras_redir;
        // With PIPELINED_BTB the registered PC belongs to the last accepted
        // request. Resolve its prediction before its data can be consumed.
        reg pending;
        wire [31:1] successor;
        wire advance_bp = PIPELINED_BTB != 0 && pending;
        wire [31:1] pc = x_redirect ? x_redirect_pc[31:1] :
                         fd_refetch ? fd_pc[31:1] : fd_ras_redir ? ras_top[31:1] :
                         advance_bp ? successor : next_pc;
        wire [31:1] lookup_pc = PIPELINED_BTB != 0 ? next_pc : pc;
        wire inhibit = restart ? (!x_redirect && fd_refetch) :
                       advance_bp ? 1'b0 : no_predict;
        wire suppress = PIPELINED_BTB != 0 ? (!pending || no_predict || tail || restart)
                                           : (inhibit || (!restart && tail));
        wire [1:0] taken, slot, len32;
        wire [31:1] target [0:1];
        for (genvar b=0; b<2; b=b+1) begin : banks
            bp_fa #(.ENTRIES(BTB_ENTRIES/2)) predictor (
                .clk(clk), .resetn(resetn), .rd_word({1'b0,lookup_pc[31:3]}),
                .rd_taken(taken[b]), .rd_slot(slot[b]), .rd_len32(len32[b]),
                .rd_target(target[b]), .upd_valid(bpu_valid && bpu_pc[2] == b),
                .upd_pc({1'b0,bpu_pc[31:3],bpu_pc[1]}), .upd_len32(bpu_len32),
                .upd_taken(bpu_taken), .upd_target(bpu_target));
        end
        wire low = taken[0] && !lookup_pc[2] && slot[0] >= lookup_pc[1];
        wire high = taken[1] && (!lookup_pc[2] || slot[1] >= lookup_pc[1]);
        assign fa_taken = !suppress && (low || high);
        assign fa_slot = slot[!low];
        assign fa_target = target[!low];
        assign fa_len32 = len32[!low];
        wire span = fa_taken && !low && fa_slot && fa_len32;
        wire is_tail = !restart && (advance_bp ? span : tail);
        assign successor = (PIPELINED_BTB != 0 ? tail : is_tail) ? tail_target :
                           fa_taken && !span ? fa_target : {lookup_pc[31:3] + 29'd1,2'b00};
        wire ready;
        wire [1:0] valid, bad, compressed, pred;
        assign fy_valid = valid[1];
        assign fy_short = compressed[1];
        assign fy_predict = pred[1];
        assign fd_valid = valid[0] || bad[0];
        assign fd_bad_span = bad[0];
        assign fd_is16 = compressed[0];
        assign fd_pred_taken = pred[0];
        m1b_fetch64 #(.REDIRECT_PUSH(1), .IBUF_LATCH(IBUF_LATCH), .LATE_PRED(PIPELINED_BTB),
                       .SPARSE_META(IBUF_SPARSE)) u_fetch (
            .clk(clk), .resetn(resetn), .flush(restart), .cmd_valid(fetch_en),
            .cmd_ready(ready), .cmd_pc(pc), .cmd_tail(is_tail), .cmd_pred_taken(fa_taken),
            .cmd_pred_slot({!low,fa_slot}), .cmd_pred_len32(fa_len32),
            .cmd_pred_target({fa_target,1'b0}), .req(i_req), .addr(i_addr),
            .gnt(i_gnt), .rvalid(i_rvalid), .rdata(i_rdata), .rerr(i_err_in),
            .take_count(pair_take ? 2'd2 : {1'b0,fd_take}), .out_valid(valid), .out_bad_span(bad),
            .out_pc0(fd_pc), .out_raw0(fd_instr), .out_is16(compressed),
            .out_pred_taken(pred), .out_pred_target0(fd_pred_target),
            .out_pc1(fy_pc), .out_raw1(fy_raw), .out_pred_target1(fy_target), .err1(fy_fault),
            .err0(fd_err), .err_hi0(fd_err_hi), .idle(fetch_idle));
        always @(posedge clk) begin
            if (!resetn) begin
                next_pc <= (USE_RESET_PC_PIN != 0) ? reset_pc[31:1] : RESET_PC[31:1];
                pending <= 0;
                no_predict <= 0;
                tail <= 0;
                tail_target <= 0;
            end else if (PIPELINED_BTB != 0) begin
                pending <= ready && fetch_en;
                // Freeze a computed successor if the next grant is delayed.
                // A restart overrides both a pending prediction and its tail.
                if (restart || pending || (ready && fetch_en)) begin
                    next_pc <= pc;
                    tail <= is_tail;
                    no_predict <= inhibit;
                end
                if (span) tail_target <= fa_target;
            end else if (ready && fetch_en) begin
                next_pc <= successor;
                if (span) tail_target <= fa_target;
                tail <= span;
                no_predict <= 0;
            end else if (restart) begin
                next_pc <= pc;
                tail <= 0;
                no_predict <= inhibit;
            end
        end
        if (FETCH64 != 1 || BP_EXTERNAL != 0 || FETCH_QDEPTH != 4 || BTB_ENTRIES < 4)
            initial $fatal(1,"FETCH64 requires internal prediction, four credits and >=4 BTB entries");
    end endgenerate
    assign bp_pred_taken_o  = fa_taken;
    assign bp_pred_target_o = {fa_target, 1'b0};
    assign bp_pred_slot_o   = fa_slot;
    assign bp_pred_len32_o  = fa_len32;

    wire        ras_push;
    wire [31:0] ras_push_val;
    ras u_ras (
        .clk       (clk),
        .resetn    (resetn),
        .ras_top   (ras_top),
        .ras_valid (ras_valid),
        .push      (ras_push),
        .push_val  (ras_push_val),
        .pop       (fd_ras_ret)
    );

    // fetch PMP: the instruction leaving F, both halves of a 32-bit instruction (as M1A IF stage)
    wire fd_pfault_lo, fd_pfault_hi2;
    pmp #(.PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY)) u_pmp_if0 (
        .pmp_addr_i(pmp_addr_flat), .pmp_cfg_i(pmp_cfg_flat), .req_addr_i(fd_pc),
        .req_exec_i(1'b1), .req_write_i(1'b0), .req_read_i(1'b0), .fault_o(fd_pfault_lo));
    pmp #(.PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY)) u_pmp_if1 (
        .pmp_addr_i(pmp_addr_flat), .pmp_cfg_i(pmp_cfg_flat), .req_addr_i(fd_pc + 32'd2),
        .req_exec_i(1'b1), .req_write_i(1'b0), .req_read_i(1'b0), .fault_o(fd_pfault_hi2));
    wire fd_pfault = (PMP_ENTRIES != 0) && (fd_pfault_lo || (!fd_is16 && fd_pfault_hi2));

    wire [31:0] cdec_expanded;
    wire        cdec_illegal;
    cdec u_cdec (.cinstr(fd_instr[15:0]), .expanded(cdec_expanded), .illegal(cdec_illegal));

    // The second instruction has no side effects until the older one completes.
    // Decode it before taking the pair. Unsupported or faulting instructions
    // remain at the queue head and use the ordinary precise trap path.
    wire [31:0] f0 = fd_is16 ? cdec_expanded : fd_instr;
    wire [31:0] fy_expanded;
    wire fy_bad_c;
    cdec y_expand (.cinstr(fy_raw[15:0]), .expanded(fy_expanded), .illegal(fy_bad_c));
    wire [31:0] f1 = fy_short ? fy_expanded : fy_raw;
    wire [6:0] op0 = f0[6:0], op1 = f1[6:0];
    wire [31:0] fy_imm;
    wire [3:0] fy_op;
    wire fy_bmu, fy_md, fy_illegal, fy_use_imm;
    idu y_decode (
        .instr(f1), .imm(fy_imm), .alu_op(fy_op), .alu_b_use_imm(fy_use_imm),
        .is_bmu(fy_bmu), .is_muldiv(fy_md), .illegal(fy_illegal),
        .rd_idx(), .rs1_idx(), .rs2_idx(), .bmu_op(), .rd_we(), .wb_sel(),
        .is_branch(), .branch_invert(), .br_type(), .is_jal(), .is_jalr(),
        .is_load(), .is_store(), .ls_funct3(), .is_amo(), .amo_is_lr(), .amo_is_sc(),
        .amo_op(), .is_csr(), .csr_op(), .csr_uses_imm(), .csr_addr(), .csr_zimm(),
        .is_mret(), .is_dret(), .md_op(), .md_is_div());
    wire fy_pmp_lo, fy_pmp_hi;
    pmp #(.PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY)) y_pmp0 (
        .pmp_addr_i(pmp_addr_flat), .pmp_cfg_i(pmp_cfg_flat), .req_addr_i(fy_pc),
        .req_exec_i(1'b1), .req_write_i(1'b0), .req_read_i(1'b0), .fault_o(fy_pmp_lo));
    pmp #(.PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY)) y_pmp1 (
        .pmp_addr_i(pmp_addr_flat), .pmp_cfg_i(pmp_cfg_flat), .req_addr_i(fy_pc + 32'd2),
        .req_exec_i(1'b1), .req_write_i(1'b0), .req_read_i(1'b0), .fault_o(fy_pmp_hi));
    wire fy_denied = PMP_ENTRIES != 0 && (fy_pmp_lo || (!fy_short && fy_pmp_hi));
    wire old_branch = op0 == `OPC_BRANCH;
    wire old_memory = op0 == `OPC_LOAD || op0 == `OPC_STORE;
    wire old_div = op0 == `OPC_OP && f0[31:25] == 7'b0000001 && f0[14];
    wire old_ok = old_memory || old_branch || op0 == `OPC_LUI || op0 == `OPC_AUIPC ||
                  op0 == `OPC_OP_IMM || (op0 == `OPC_OP && !old_div);
    wire fy_ctl = op1 == `OPC_BRANCH || op1 == `OPC_JAL || op1 == `OPC_JALR;
    wire fy_simple = op1 == `OPC_LUI || op1 == `OPC_AUIPC ||
                     op1 == `OPC_OP_IMM || op1 == `OPC_OP;
    wire fy_src1 = op1 != `OPC_LUI && op1 != `OPC_AUIPC && op1 != `OPC_JAL;
    wire fy_src2 = op1 == `OPC_BRANCH || op1 == `OPC_OP;
    wire raw_pair = !old_branch && op0 != `OPC_STORE && f0[11:7] != 0 &&
        ((fy_src1 && f0[11:7] == f1[19:15]) || (fy_src2 && f0[11:7] == f1[24:20]));
    // Leave returns to slot 0 for RAS handling. Do not train a branch
    // speculatively behind a potentially faulting memory transaction.
    wire fy_return = op1 == `OPC_JALR && f1[11:7] == 0 && f1[19:15] == 1;
    wire serialize_debug;
    assign pair_take = ISSUE_WIDTH == 2 && fd_take && fy_valid && !fd_pred_taken &&
        !fd_err && !fd_pfault && !fy_fault && !fy_denied && !serialize_debug &&
        old_ok && !raw_pair && !fy_illegal && !(fy_short && fy_bad_c) && !fy_md && !fy_bmu &&
        (fy_simple || (fy_ctl && !fy_return)) &&
        !((old_branch || (old_memory && BUS_ERR_EN != 0)) && (fy_ctl || fy_predict));

    reg y_valid_q, y_short, y_predict, y_use_imm, y_src1, y_src2;
    wire y_valid = ISSUE_WIDTH == 2 && y_valid_q;
    reg [31:0] y_pc, y_raw, y_instr, y_target, y_imm;
    reg [3:0] y_op;
    always @(posedge clk) begin
        if (!resetn || x_trap || w_berr || x_dbg_enter) y_valid_q <= 0;
        else if (!x_valid || x_adv) begin
            y_valid_q <= pair_take && !load_miss;
            if (pair_take) begin
                y_pc <= fy_pc;
                y_raw <= fy_raw;
                y_instr <= f1;
                y_target <= fy_target;
                y_short <= fy_short;
                y_predict <= fy_predict;
                y_imm <= fy_imm;
                y_op <= fy_op;
                y_use_imm <= fy_use_imm;
                y_src1 <= fy_src1;
                y_src2 <= fy_src2;
            end
        end
    end

    // F/X register
    always @(posedge clk) begin
        if (!resetn) begin
            x_valid <= 1'b0; x_pc <= 32'h0; x_instr <= 32'h0; x_raw <= 32'h0; x_is16 <= 1'b0;
            x_ptaken <= 1'b0; x_ptarget <= 32'h0; x_ferr <= 1'b0; x_ferr_hi <= 1'b0;
            x_pfault <= 1'b0; x_pfault_hi <= 1'b0;
        end else if (x_trap || w_berr || x_dbg_enter) begin
            x_valid <= 1'b0;
        end else if (!x_valid || x_adv) begin
            x_valid <= fd_take && !load_miss;
            if (fd_take) begin
                x_pc      <= fd_pc;
                x_instr   <= fd_is16 ? cdec_expanded : fd_instr;
                x_raw     <= fd_is16 ? {16'h0, fd_instr[15:0]} : fd_instr;
                x_is16    <= fd_is16;
                x_ptaken  <= fd_pred_taken | fd_ras_ret;
                x_ptarget <= fd_ras_ret ? ras_top : fd_pred_target;
                x_ferr    <= fd_err;
                x_ferr_hi <= fd_err_hi;
                x_pfault  <= fd_pfault;
                x_pfault_hi <= !fd_pfault_lo;
            end
        end
    end

    // =========================================================================
    // X: decode
    // =========================================================================
    wire [ 4:0] id_rd, id_rs1, id_rs2;
    wire [31:0] id_imm;
    wire [ 3:0] id_alu_op;
    wire        id_use_imm, id_is_bmu, id_rd_we;
    wire [ 4:0] id_bmu_op;
    wire [ 2:0] id_wb_sel;
    wire        id_is_branch, id_br_inv, id_is_jal, id_is_jalr, id_is_load, id_is_store;
    wire [ 1:0] id_br_type;
    wire [ 2:0] id_ls_f3;
    wire        id_is_amo, id_lr, id_sc;
    wire [ 3:0] id_amo_op;
    wire        id_is_csr, id_csr_imm;
    wire [ 1:0] id_csr_op;
    wire [11:0] id_csr_addr;
    wire [31:0] id_csr_zimm;
    wire        id_is_mret, id_is_dret, id_is_md, id_md_is_div, id_illegal;
    wire [ 2:0] id_md_op;
    idu #(.RV32A(RV32A)) u_idu (
        .instr(x_instr), .rd_idx(id_rd), .rs1_idx(id_rs1), .rs2_idx(id_rs2), .imm(id_imm),
        .alu_op(id_alu_op), .alu_b_use_imm(id_use_imm), .is_bmu(id_is_bmu), .bmu_op(id_bmu_op),
        .rd_we(id_rd_we), .wb_sel(id_wb_sel), .is_branch(id_is_branch), .branch_invert(id_br_inv),
        .br_type(id_br_type), .is_jal(id_is_jal), .is_jalr(id_is_jalr), .is_load(id_is_load),
        .is_store(id_is_store), .ls_funct3(id_ls_f3), .is_amo(id_is_amo), .amo_is_lr(id_lr),
        .amo_is_sc(id_sc), .amo_op(id_amo_op), .is_csr(id_is_csr), .csr_op(id_csr_op),
        .csr_uses_imm(id_csr_imm), .csr_addr(id_csr_addr), .csr_zimm(id_csr_zimm),
        .is_mret(id_is_mret), .is_dret(id_is_dret), .is_muldiv(id_is_md), .md_op(id_md_op),
        .md_is_div(id_md_is_div), .illegal(id_illegal)
    );
    wire [6:0]  x_opc       = x_instr[6:0];
    wire        x_is_ecall  = (x_instr == 32'h0000_0073);
    wire        x_is_ebreak = (x_instr == 32'h0010_0073);
    wire        x_is_wfi    = (x_instr == 32'h1050_0073);
    wire        x_is_fencei = (x_opc == `OPC_FENCE) && (x_instr[14:12] == 3'b001);
    wire        x_is_mul    = id_is_md && !id_md_is_div;
    wire        x_is_div    = id_is_md &&  id_md_is_div;
    // RV32A (id_is_amo is 0 unless RV32A = 1)
    wire        x_lr        = id_is_amo && id_lr;
    wire        x_sc        = id_is_amo && id_sc;
    wire        x_amo       = id_is_amo && !id_lr && !id_sc;   // read-modify-write
    wire        x_st_like   = id_is_store || x_sc || x_amo;    // store / AMO cause, PMP write check
    wire        x_is_mem    = id_is_load || id_is_store || id_is_amo;   // has a data address
    wire [31:0] x_len       = x_is16 ? 32'd2 : 32'd4;
    wire [31:0] x_pc_next   = x_pc + x_len;
    wire [31:0] x_pc_imm    = x_pc + id_imm;
    // register operands actually read (avoids false load-use stalls)
    wire        x_use_rs1 = !(x_opc == `OPC_LUI || x_opc == `OPC_AUIPC || x_opc == `OPC_JAL ||
                              (id_is_csr && id_csr_imm) || x_opc == `OPC_SYSTEM && !id_is_csr ||
                              x_opc == `OPC_FENCE);
    wire        x_use_rs2 = id_is_branch || id_is_store || (x_opc == `OPC_OP) || x_sc || x_amo;

    // CSR legality (same list as M1A, no debug CSRs)
    function csr_implemented;
        input [11:0] a;
        begin
            case (a)
                12'h300, 12'h301, 12'h304, 12'h305, 12'h310, 12'h320,
                12'h340, 12'h341, 12'h342, 12'h343, 12'h344,
                12'hb00, 12'hb02, 12'hb80, 12'hb82,
                12'hc00, 12'hc02, 12'hc80, 12'hc82,
                12'hf11, 12'hf12, 12'hf13, 12'hf14, 12'hf15:
                    csr_implemented = 1'b1;
                default: csr_implemented =
                    ((a >= 12'h323) && (a <= 12'h33f)) ||
                    ((a >= 12'hb03) && (a <= 12'hb1f)) ||
                    ((a >= 12'hb83) && (a <= 12'hb9f)) ||
                    ((a >= 12'h3a0) && (a <= 12'h3af)) ||      // PMP CSRs: always present (WARL, as M1A)
                    ((a >= 12'h3b0) && (a <= 12'h3ef)) ||
                    ((DEBUG_EN != 0) && (a >= 12'h7a0) && (a <= 12'h7a4));   // triggers (dcsr / dpc: debug mode only)
            endcase
        end
    endfunction
    wire        x_csr_we      = id_is_csr && ((id_csr_op == `CSR_OP_W) || (x_instr[19:15] != 5'd0));
    wire        x_csr_illegal = id_is_csr && (!csr_implemented(id_csr_addr) ||
                                              (id_csr_addr[11:10] == 2'b11 && x_csr_we));
    wire        x_illegal     = (id_illegal && !x_is_ecall && !x_is_ebreak) || id_is_dret || x_csr_illegal;

    // =========================================================================
    // W-stage registers (declared before forwarding)
    // =========================================================================
    reg         w_valid;
    reg  [31:0] w_pc, w_raw, w_result;
    reg  [ 4:0] w_rd;
    reg         w_we;
    reg  [ 1:0] w_kind;          // 0 result register, 1 load, 2 mul
    reg         w_mem;           // waits for a data response
    reg  [ 2:0] w_f3;
    reg  [ 1:0] w_alo;
    reg  [31:0] w_addr;                  // access address (mtval of a bus error)
    reg         w_store;
    reg         w_lr;                    // LR: sets the reservation when it commits
    wire        w_done = w_valid && (!w_mem || d_rvalid);
    wire        w_late = w_valid && w_we && (w_rd != 5'd0) && (w_kind != 2'd0);

    // =========================================================================
    // X: register file read, forwarding, load/MUL-use hazard
    // =========================================================================
    wire [31:0] rf_rs1, rf_rs2;
    wire        rf_we;
    wire [ 4:0] rf_wa;
    wire [31:0] rf_wd;
    reg wy_valid_q;
    wire wy_valid = ISSUE_WIDTH == 2 && wy_valid_q;
    reg [31:0] wy_pc, wy_raw, wy_value;
    reg [4:0] wy_rd;
    wire [4:0] ys1 = y_instr[19:15], ys2 = y_instr[24:20];
    wire [31:0] yr1, yr2;
    wire wy_fwd = wy_valid && wy_rd != 0;
    wire wy_write = c1_valid && wy_rd != 0;
    rfu #(.RF_LATCH(RF_LATCH), .DBG_PARALLEL(DBG_PARALLEL)) u_rf (
        .ys1_idx(ys1), .ys2_idx(ys2), .ys1_data(yr1), .ys2_data(yr2),
        .y_we(wy_write), .yd_idx(wy_rd), .yd_data(wy_value),
        .clk(clk), .resetn(resetn),
        .rs1_idx(id_rs1), .rs1_data(rf_rs1), .rs2_idx(id_rs2), .rs2_data(rf_rs2),
        .we(rf_we), .rd_idx(rf_wa), .rd_data(rf_wd),
        .dbg_acc_en(acc_active && acc_gpr), .dbg_acc_write(dm_acc_write), .dbg_acc_idx(dm_acc_regno[4:0]),
        .dbg_acc_wdata(dm_acc_wdata), .dbg_acc_rdata(acc_gpr_rdata)
    );
    wire w_fwd_ok = w_valid && w_we && (w_rd != 5'd0) && (w_kind == 2'd0);
    wire [31:0] rs1_v = wy_fwd && wy_rd == id_rs1 ? wy_value :
                         w_fwd_ok && w_rd == id_rs1 ? w_result : rf_rs1;
    wire [31:0] rs2_v = wy_fwd && wy_rd == id_rs2 ? wy_value :
                         w_fwd_ok && w_rd == id_rs2 ? w_result : rf_rs2;
    wire [31:0] ya = wy_fwd && wy_rd == ys1 ? wy_value :
                         w_fwd_ok && w_rd == ys1 ? w_result : yr1;
    wire [31:0] yb = wy_fwd && wy_rd == ys2 ? wy_value :
                         w_fwd_ok && w_rd == ys2 ? w_result : yr2;
    wire pending = w_late && !(wy_fwd && wy_rd == w_rd);
    wire y_hz = y_valid && pending && ((y_src1 && w_rd == ys1) || (y_src2 && w_rd == ys2));
    // Only bypass into equality and store data. Address generation, ordered
    // comparisons and atomics still interlock. Never consume a pending response.
    wire [31:0] ld_result;
    wire late_rs1 = pending && x_use_rs1 && (w_rd == id_rs1);
    wire late_rs2 = pending && x_use_rs2 && (w_rd == id_rs2);
    wire load_ready = (w_kind == 2'd1) && d_rvalid && !w_berr;
    wire load_eq = load_ready && id_is_branch && (id_br_type == 2'b00);
    wire load_store = load_ready && id_is_store && late_rs2;
    wire x_hz = x_valid && (y_hz || (!load_eq && (late_rs1 || (late_rs2 && !load_store))));

    // =========================================================================
    // X: execute
    // =========================================================================
    wire [31:0] op_b = id_use_imm ? id_imm : rs2_v;
    wire [31:0] alu_res;
    wire        cmp_eq, cmp_lt_s, cmp_lt_u;
    alu u_alu (.op_a(rs1_v), .op_b(op_b), .alu_op(id_alu_op), .result(alu_res),
               .cmp_eq(cmp_eq), .cmp_lt_s(cmp_lt_s), .cmp_lt_u(cmp_lt_u));
    wire [31:0] bmu_res;
    bmu u_bmu (.op_a(rs1_v), .op_b(op_b), .bmu_op(id_bmu_op), .result(bmu_res));

    wire [31:0] y_alu;
    wire y_eq, y_lt, y_ltu;
    alu #(.CARRY_SELECT(Y_CARRY_SELECT)) second_alu (.op_a(ya), .op_b(y_use_imm ? y_imm : yb), .alu_op(y_op),
        .result(y_alu), .cmp_eq(y_eq), .cmp_lt_s(y_lt), .cmp_lt_u(y_ltu));
    wire y_branch = y_valid && y_instr[6:0] == `OPC_BRANCH;
    wire y_jal = y_valid && y_instr[6:0] == `OPC_JAL;
    wire y_jalr = y_valid && y_instr[6:0] == `OPC_JALR;
    wire [31:0] y_next = y_pc + (y_short ? 32'd2 : 32'd4);
    wire [31:0] y_rel = y_pc + y_imm;
    wire [31:0] y_result = y_jal || y_jalr ? y_next :
                           y_instr[6:0] == `OPC_AUIPC ? y_rel : y_alu;
    // A single direction, target, redirect and BTB update per pair.
    wire use_y_pc = y_valid && !id_is_branch;

    // If both operands name the same pending load, equality is unconditional.
    wire [31:0] eq_other = late_rs1 ? rs2_v : rs1_v;
    wire bypass_eq = load_eq && (late_rs1 || late_rs2);
    wire br_eq = (late_rs1 && late_rs2) || (ld_result == eq_other);
    wire [1:0] br_type = y_branch ? y_instr[14:13] : id_br_type;
    wire br_cond = br_type == 0 ? (y_branch ? y_eq : cmp_eq) :
                   br_type == 2 ? (y_branch ? y_lt : cmp_lt_s) : (y_branch ? y_ltu : cmp_lt_u);
    wire br_taken = (id_is_branch || y_branch) && ((y_branch ? y_instr[12] : id_br_inv) ^ br_cond);
    wire act_taken = br_taken || id_is_jal || id_is_jalr || y_jal || y_jalr;
    wire [31:0] rel_target = use_y_pc ? y_rel : x_pc_imm;
    wire [31:0] act_target = y_jalr ? (y_alu & ~32'd1) :
                             id_is_jalr ? (alu_res & ~32'd1) : rel_target;
    wire [31:0] act_next = act_taken ? act_target : use_y_pc ? y_next : x_pc_next;
    wire [31:0] pred_next = use_y_pc ? (y_predict ? y_target : y_next) :
                                      (x_ptaken ? x_ptarget : x_pc_next);
    wire        x_mispred  = !bypass_eq && ((act_next != pred_next) || (y_valid && id_is_branch && br_taken));

    // Keep returning SRAM data off the combinational fetch address path.
    // On a miss squash only the incoming X valid bit. The registered BTB
    // update supplies the actual direction and target on the following cycle.
    wire load_taken = id_br_inv ^ br_eq;
    wire y_advance = x_adv && y_valid && !(id_is_branch && (bypass_eq ? load_taken : br_taken));
    assign load_miss = x_adv && bypass_eq &&
                       (load_taken ? (y_valid || x_pc_imm != pred_next) : (x_pc_next != pred_next));
    always @(posedge clk)
        if (!resetn) recover_load <= 1'b0;
        else         recover_load <= load_miss;

    wire [31:1] fallthrough = bpu_pc + (bpu_len32 ? 31'd2 : 31'd1);
    wire [31:0] recovery_pc = {bpu_taken ? bpu_target : fallthrough, 1'b0};

    // CSR file (M-mode; debug / trigger / PMP inputs tied off)
    wire [31:0] csr_rdata, mtvec_o, mepc_o, irq_cause;
    wire        irq_pending, irq_wake_pending;
    wire [31:0] x_csr_wdata = id_csr_imm ? id_csr_zimm : rs1_v;
    reg         x_wfi_sleep;
    wire        x_csr_wr_now;            // CSR write performed this cycle
    wire [31:0] trap_cause, trap_mtval;
    csr #(.INSTRET_FAST(INSTRET_FAST), .RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY),
               .MIMPID(MIMPID), .NMI_EN(NMI_EN), .NMI_CAUSE(NMI_CAUSE)) u_csr (
        .clk(clk), .resetn(resetn), .wfi_sleep_i(x_wfi_sleep), .nmi_i(nmi_i),   // gated by NMI_EN in csr.v
        .csr_raddr(id_csr_addr), .csr_rdata(csr_rdata),
        .csr_we(x_csr_wr_now), .csr_waddr(id_csr_addr), .csr_op(id_csr_op), .csr_wdata(x_csr_wdata),
        .csr_old_val(csr_rdata),
        .instr_retired(x_adv), .retire_pair(y_advance), .instr_unretire(w_berr), .undo_pair(wy_valid),
        .trap_enter(x_trap || w_berr), .trap_pc(w_berr ? w_pc : x_pc), .trap_cause(trap_cause), .trap_mtval(trap_mtval),
        .trap_exit(x_adv && id_is_mret),
        .debug_csr_we(acc_csr_we), .debug_csr_waddr(dm_acc_regno[11:0]), .debug_csr_wdata(dm_acc_wdata),
        .debug_csr_rdata(acc_csr_rdata),
        .debug_halt_enter(x_dbg_enter), .debug_halt_pc(x_pc), .debug_halt_cause(dbg_cause),
        .dpc_o(dpc_o), .dcsr_step_o(dcsr_step), .dcsr_stepie_o(dcsr_stepie), .dcsr_ebreakm_o(dcsr_ebreakm),
        .trigger_csr_rdata(trig_csr_rdata), .trigger_debug_csr_rdata(DBG_PARALLEL != 0 ? 32'b0 : trig_dbg_rdata),
        .trigger_csr_we(trig_csr_we), .trigger_csr_waddr(trig_csr_waddr), .trigger_csr_wdata(trig_csr_wdata),
        .trigger_debug_csr_we(trig_dbg_we), .trigger_debug_csr_waddr(trig_dbg_waddr), .trigger_debug_csr_wdata(trig_dbg_wdata),
        .irq_external_pulse(irq_external_pulse), .mtip(mtip), .msip(msip), .meip(meip),
        .mtvec_o(mtvec_o), .mepc_o(mepc_o), .irq_pending(irq_pending),
        .irq_wake_pending(irq_wake_pending), .irq_cause(irq_cause),
        .pmp_addr_o(pmp_addr_flat), .pmp_cfg_o(pmp_cfg_flat)
    );

    // result written back for non-load / non-MUL instructions
    reg [31:0] x_result;
    reg        div_started, div_have;
    reg [31:0] div_res_q;
    always @* begin
        case (id_wb_sel)
            `WB_SEL_PCIMM: x_result = x_pc_imm;
            `WB_SEL_PC4  : x_result = x_pc_next;
            `WB_SEL_CSR  : x_result = csr_rdata;
            `WB_SEL_MD   : x_result = div_res_q;
            default      : x_result = id_is_bmu ? bmu_res : alu_res;
        endcase
    end

    // =========================================================================
    // X: memory request
    // =========================================================================
    wire [31:0] st_wdata;
    wire [ 3:0] st_be;
    lsu u_lsu_x (.addr_lo(alu_res[1:0]), .wdata_raw(load_store ? ld_result : rs2_v), .funct3(id_ls_f3), .is_store(1'b1),
                 .mem_rdata(32'h0), .mem_wdata(st_wdata), .mem_wstrb(st_be), .ld_result());
    wire [1:0] align_bits = TRIGGER_EARLY != 0 ?
                            rs1_v[1:0] + id_imm[1:0] : alu_res[1:0];
    wire x_misaligned = x_is_mem &&
                        (((id_ls_f3[1:0] == 2'b10) && (align_bits != 2'b00)) ||
                         ((id_ls_f3[1:0] == 2'b01) && align_bits[0]));
    reg  x_mem_issued;               // request accepted while X could not leave yet

    // =========================================================================
    // X: RV32A (M1A v1.x semantics)
    //   LR  : a load; the reservation is set when it commits in W
    //   SC  : waits for an empty W; succeeds (store, rd = 0) when the reservation covers the word,
    //         else no access (rd = 1); the reservation is cleared either way
    //   AMO : waits for an empty W, reads in X (amo_ph 0 -> 1), computes, then leaves X as a store
    //         carrying the old value for rd; a read error is a store / AMO access fault in X
    //   the reservation is also cleared by any trap, any AMO and a committed store to the word
    //   (M1A rule, stricter than Spike); misaligned LR -> cause 4, SC / AMO -> cause 6; PMP
    //   checks LR as read and SC / AMO as write (also a failing SC, as Spike)
    // =========================================================================
    reg         res_valid;
    reg  [31:2] res_addr;
    reg  [ 1:0] amo_ph;                  // 0 read not issued, 1 read in flight, 2 old value held
    reg         amo_rerr;                // AMO read beat returned a bus error
    reg  [31:0] amo_old, amo_new;
    wire        x_sc_ok   = res_valid && (res_addr == alu_res[31:2]);
    wire        x_mem_req = id_is_load || id_is_store || x_lr || (x_sc && x_sc_ok) || (x_amo && amo_ph == 2'd2);
    wire        x_a_wait  = ((x_sc || x_amo) && w_valid) || (x_amo && amo_ph != 2'd2 && !amo_rerr);
    wire        amo_rd_req;              // AMO read beat (assigned after the trap logic)
    function [31:0] amo_compute;
        input [3:0]  op;
        input [31:0] a, b;
        begin
            case (op)
                `AMO_OP_SWAP: amo_compute = b;
                `AMO_OP_XOR : amo_compute = a ^ b;
                `AMO_OP_OR  : amo_compute = a | b;
                `AMO_OP_AND : amo_compute = a & b;
                `AMO_OP_MIN : amo_compute = ($signed(a) < $signed(b)) ? a : b;
                `AMO_OP_MAX : amo_compute = ($signed(a) > $signed(b)) ? a : b;
                `AMO_OP_MINU: amo_compute = (a < b) ? a : b;
                `AMO_OP_MAXU: amo_compute = (a > b) ? a : b;
                default     : amo_compute = a + b;
            endcase
        end
    endfunction
    always @(posedge clk) begin
        if (!resetn) begin
            res_valid <= 1'b0; res_addr <= 30'h0; amo_ph <= 2'd0; amo_rerr <= 1'b0;
            amo_old <= 32'h0; amo_new <= 32'h0;
        end else begin
            if (x_adv || x_trap || w_berr || !x_valid) begin
                amo_ph <= 2'd0; amo_rerr <= 1'b0;
            end else if (amo_ph == 2'd0) begin
                if (amo_rd_req && d_gnt) amo_ph <= 2'd1;
            end else if (amo_ph == 2'd1 && d_rvalid) begin
                if (d_err_in) amo_rerr <= 1'b1;
                else begin
                    amo_ph  <= 2'd2;
                    amo_old <= d_rdata;
                    amo_new <= amo_compute(id_amo_op, d_rdata, rs2_v);
                end
            end
            if (x_trap || w_berr || x_dbg_enter || (x_adv && (x_sc || x_amo)))
                res_valid <= 1'b0;
            else if (w_done && w_lr)
                begin res_valid <= 1'b1; res_addr <= w_addr[31:2]; end
            else if (w_done && w_store && (w_addr[31:2] == res_addr))
                res_valid <= 1'b0;
        end
    end
    reg  d_req_wait;                 // a data request was presented last cycle and not granted: keep it (OBI)
    reg  x_redirected;               // this X instruction already redirected fetch

    // =========================================================================
    // Debug (DEBUG_EN = 1): halt at an X instruction boundary, before the instruction executes
    //   causes (dcsr.cause, priority as M1A v1.x): trigger 2 > ebreak (dcsr.ebreakm) 1 > haltreq 3 >
    //   step 4; dpc = the X instruction (for step: the next one, after the stepped instruction left
    //   X or trapped). An instruction that already started (request issued / AMO read / divide) is
    //   finished first; a pending interrupt is taken first (the handler's first instruction halts).
    //   In debug mode nothing executes, fetch is off; resume redirects to dpc (dcsr.step re-arms
    //   single step, interrupts masked while stepping unless dcsr.stepie). Abstract access to GPRs
    //   and CSRs only while halted. Address / data triggers: trigger.v (mcontrol6, action = debug).
    // =========================================================================
    wire        dbg_en       = (DEBUG_EN != 0);
    wire        halt_req_in  = dbg_en && dm_halt_req;
    wire        resume_in    = dbg_en && dm_resume_req;
    reg         dbg_mode, halt_pend, step_arm, step_done;
    assign      acc_gpr      = (dm_acc_regno[15:5] == 11'b0001_0000_000);
    wire        acc_csr      = (dm_acc_regno[15:12] == 4'h0);
    assign      acc_active   = dbg_en && dm_acc_en && dbg_mode;
    assign      acc_csr_we   = acc_active && acc_csr && dm_acc_write;
    // Trigger's read_csr already returns zero for all other CSR numbers.
    // Preserve the upper address check even for inactive debug requests.
    generate if (DBG_PARALLEL != 0) begin : g_debug_parallel
        assign dm_acc_rdata = ({32{acc_gpr}} & acc_gpr_rdata) |
                              ({32{acc_csr}} & (acc_csr_rdata | trig_dbg_rdata));
    end else begin : g_debug_serial
        assign dm_acc_rdata = acc_gpr ? acc_gpr_rdata : acc_csr ? acc_csr_rdata : 32'h0;
    end endgenerate
    assign dm_acc_err     = dbg_en && dm_acc_en && (!dbg_mode || !(acc_gpr || acc_csr));
    assign dm_hart_halted = dbg_mode;

    wire        trig_x_hit, trig_m_hit, trig_m_ld_unused, trig_m_st_unused;
    wire [ 1:0] trig_x_idx, trig_m_idx;
    wire [ 2:0] x_acc_size = (id_ls_f3[1:0] == 2'b01) ? 3'd2 : (id_ls_f3[1:0] == 2'b10) ? 3'd3 : 3'd1;
    // the X instruction has started (request presented or accepted, AMO read, divide): finish it first
    wire x_started  = x_mem_issued || d_req_wait || (x_amo && amo_ph != 2'd0) || div_started;
    wire dbg_trig   = dbg_en && (trig_x_hit || trig_m_hit);
    wire dbg_ebrk   = dbg_en && x_is_ebreak && dcsr_ebreakm;
    wire x_dbg_req  = x_valid && !dbg_mode && !x_started && (dbg_trig || dbg_ebrk || halt_pend || step_done);
    // The legacy debug comparator checks only slot 0. Serialize from the
    // first trigger configuration write until reset, including the write edge.
    reg trigger_configured;
    always @(posedge clk)
        if (!resetn) trigger_configured <= 0;
        else if (trig_csr_we || trig_dbg_we) trigger_configured <= 1;
    assign serialize_debug = dbg_en && (trigger_configured || trig_csr_we || trig_dbg_we ||
                              step_arm || step_done || dbg_mode || halt_pend || halt_req_in);
    wire dbg_resume = dbg_mode && resume_in;
    assign dbg_cause = dbg_trig ? 3'd2 : dbg_ebrk ? 3'd1 : (halt_pend || halt_req_in) ? 3'd3 : 3'd4;
    trigger #(.TRIGGER_EARLY(TRIGGER_EARLY)) u_trigger (
        .clk(clk), .resetn(resetn),
        .csr_raddr(id_csr_addr), .csr_rdata(trig_csr_rdata),
        .csr_we(trig_csr_we), .csr_waddr(trig_csr_waddr), .csr_wdata(trig_csr_wdata),
        .debug_csr_raddr(dm_acc_regno[11:0]), .debug_csr_rdata(trig_dbg_rdata),
        .debug_csr_we(trig_dbg_we), .debug_csr_waddr(trig_dbg_waddr), .debug_csr_wdata(trig_dbg_wdata),
        .ex_valid(dbg_en && x_valid && !dbg_mode), .ex_pc(x_pc), .ex_is_16bit(x_is16),
        .ex_trigger_hit(trig_x_hit), .ex_trigger_idx(trig_x_idx),
        .mem_valid(dbg_en && x_valid && x_is_mem && !x_misaligned && !x_hz && !dbg_mode), .mem_cancel(1'b0),
        .mem_is_load(id_is_load || x_lr || x_amo), .mem_is_store(x_st_like), .mem_size(x_acc_size),
        // All memory opcodes use ADD with the decoded immediate, including AMOs.
        .mem_addr(TRIGGER_EARLY != 0 ? rs1_v : alu_res), .mem_offset(id_imm),
        .mem_trigger_hit(trig_m_hit), .mem_trigger_idx(trig_m_idx),
        .mem_trigger_is_load(trig_m_ld_unused), .mem_trigger_is_store(trig_m_st_unused),
        .fire_valid(x_dbg_enter && dbg_trig), .fire_idx(trig_x_hit ? trig_x_idx : trig_m_idx));

    always @(posedge clk) begin
        if (!resetn) begin
            dbg_mode <= 1'b0; halt_pend <= 1'b0; step_arm <= 1'b0; step_done <= 1'b0;
        end else begin
            if (x_dbg_enter)
                halt_pend <= 1'b0;
            else if (halt_req_in && !dbg_mode)
                halt_pend <= 1'b1;
            if (x_dbg_enter) begin
                dbg_mode <= 1'b1; step_arm <= 1'b0; step_done <= 1'b0;
            end else if (dbg_resume) begin
                dbg_mode <= 1'b0; step_arm <= dcsr_step;
            end else if (step_arm && (x_adv || x_trap)) begin
                step_arm <= 1'b0; step_done <= 1'b1;
            end
        end
    end

    // =========================================================================
    // X: traps
    // =========================================================================
    wire x_ifault = x_valid && (x_ferr || x_pfault);   // instruction access fault (bus error / PMP)
    // data PMP on the X-stage address (no request is issued for a faulting access)
    wire pmp_d_fault;
    pmp #(.PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY)) u_pmp_d (
        .pmp_addr_i(pmp_addr_flat), .pmp_cfg_i(pmp_cfg_flat), .req_addr_i(alu_res),
        .req_exec_i(1'b0), .req_write_i(x_st_like), .req_read_i(!x_st_like), .fault_o(pmp_d_fault));
    wire x_dfault = (PMP_ENTRIES != 0) && x_is_mem && !x_misaligned && pmp_d_fault;
    wire x_exc = x_valid && (x_ifault || x_illegal || x_is_ecall || x_is_ebreak || amo_rerr ||
                             (!x_hz && (x_misaligned || x_dfault)));
    wire x_irq = x_valid && irq_pending && !x_mem_issued && !d_req_wait && !x_is_wfi && !x_redirected && !div_started &&
                 !(x_amo && (amo_ph != 2'd0)) && !((step_arm || step_done) && !dcsr_stepie);
    // A trap is taken only when the older instruction in W has completed (or W is empty): the trap
    // entry then follows every older commit, and an older access that still reports an error
    // (bus error, P1.6) is taken first. Until then the X instruction neither issues a memory
    // request nor redirects fetch.
    assign x_dbg_enter = x_dbg_req && !x_irq && (!w_valid || w_done) && !w_berr;
    assign x_trap = x_valid && !x_mem_issued && (x_irq || (x_exc && !x_dbg_req)) && (!w_valid || w_done) && !w_berr;
    assign amo_rd_req = x_valid && x_amo && (amo_ph == 2'd0) && !w_valid && !x_hz && !x_exc && !x_trap && !x_dbg_req;
    assign trap_cause = w_berr ? (w_store ? `MCAUSE_STORE_ACCESS_FAULT : `MCAUSE_LOAD_ACCESS_FAULT) :
                        // an interrupt is taken before the X instruction executes: it wins over the
                        // instruction's own exception (that exception recurs after the handler returns)
                        (x_exc && !x_irq) ? (x_ifault    ? `MCAUSE_INSTR_ACCESS_FAULT :
                                 x_is_ecall  ? `MCAUSE_ECALL_MMODE :
                                 x_is_ebreak ? `MCAUSE_BREAKPOINT :
                                 x_illegal   ? `MCAUSE_ILLEGAL_INSTRUCTION :
                                 amo_rerr    ? `MCAUSE_STORE_ACCESS_FAULT :
                                 x_misaligned ? (x_st_like ? `MCAUSE_STORE_ADDR_MISALIGNED : `MCAUSE_LOAD_ADDR_MISALIGNED)
                                              : (x_st_like ? `MCAUSE_STORE_ACCESS_FAULT : `MCAUSE_LOAD_ACCESS_FAULT))
                              : irq_cause;
    assign trap_mtval = w_berr ? w_addr :
                        (!x_exc || x_irq) ? 32'h0 :
                        x_ifault    ? ((x_pfault ? x_pfault_hi : x_ferr_hi) ? x_pc + 32'd2 : x_pc) :
                        x_is_ecall  ? 32'h0 :
                        x_is_ebreak ? x_pc :
                        x_illegal   ? x_instr : alu_res;

    // =========================================================================
    // X: stalls, advance, redirect
    // =========================================================================
    wire x_mem_wait   = x_mem_req && !x_mem_issued && !d_gnt;
    wire x_div_wait   = x_is_div && !div_have;
    wire x_wfi_wait   = x_is_wfi && !irq_wake_pending && !halt_pend && !halt_req_in && !step_arm;   // halt / step: WFI is a NOP
    wire x_fence_wait = x_is_fencei && w_valid;
    wire x_stall      = x_hz || x_mem_wait || x_div_wait || x_wfi_wait || x_fence_wait || x_a_wait;
    wire w_free       = !w_valid || w_done;
    // For an advancing instruction W must already be free and error-free.
    // A debug request also blocks advance independently of exception priority.
    // Evaluate the remaining trap terms in parallel with the trigger hit.
    wire block_advance = x_stall || !w_free || w_berr ||
                         (!x_mem_issued && (x_irq || x_exc)) || x_dbg_req;
    assign x_adv = STALL_PARALLEL != 0 ? x_valid && !block_advance :
                   x_valid && !x_trap && !x_stall && w_free && !w_berr && !x_dbg_req;
    // BUS_ERR_EN: no new memory request while the access in W may still report an error (it is
    // allowed in the cycle the response arrives without one), so a faulting access is never
    // followed by a younger access that already reached memory
    wire bus_hold = (BUS_ERR_EN != 0) && w_valid && w_mem && !(d_rvalid && !d_err_in);

    assign d_req   = (x_valid && x_mem_req && !x_mem_issued && !x_hz && !x_a_wait && !x_trap && !x_exc && !bus_hold && !w_berr &&
                      !x_dbg_req) || amo_rd_req;
    assign d_we    = !amo_rd_req && x_st_like;
    assign d_be    = (!amo_rd_req && x_st_like) ? st_be : 4'hf;
    assign d_addr  = alu_res;
    assign d_wdata = x_amo ? amo_new : st_wdata;

    // a PMP CSR write refetches the next instruction, so its fetch check (made when it leaves F)
    // uses the new settings (PMP takes effect synchronously without paging)
    wire x_pmp_wr = (PMP_ENTRIES != 0) && id_is_csr && x_csr_we &&
                    (id_csr_addr >= 12'h3a0) && (id_csr_addr <= 12'h3ef);
    // FENCE.I: no redirect at all (not even a stale-prediction mispredict) until W is empty, so its
    // refetch is never issued before the older stores complete
    wire redir_ctl  = x_valid && !x_redirected && !x_hz && !x_trap && !x_exc && !x_fence_wait && !w_berr && !x_dbg_req &&
                      (x_mispred || id_is_mret || x_is_fencei);   // (x_fence_wait already excluded above)
    // PMP refetch when the CSR write happens (x_adv), even if this instruction already redirected
    // fetch earlier (e.g. a stale BTB prediction corrected while it waited): found by formal
    wire pmp_refetch = x_pmp_wr && x_adv;
    assign x_redirect    = recover_load || x_trap || w_berr || redir_ctl || pmp_refetch || x_dbg_enter || dbg_resume;
    assign x_redirect_pc = recover_load ? recovery_pc :
                           dbg_resume ? dpc_o :          // resume at dpc (fetch restarts)
                           x_dbg_enter ? x_pc :         // entry: flush only (fetch_en is low)
                           (x_trap || w_berr) ? mtvec_o :
                           id_is_mret ? mepc_o :
                           (x_is_fencei || x_pmp_wr) ? x_pc_next : act_next;
    assign x_csr_wr_now  = x_adv && id_is_csr && x_csr_we;

    // RAS push on a call that retires; BTB update registered (next cycle)
    assign ras_push     = x_adv && ((id_is_jal && id_rd == 1) || (y_jal && y_instr[11:7] == 1));
    assign ras_push_val = y_jal ? y_next : x_pc_next;

    // DIV control
    wire div_start = x_valid && x_is_div && !div_started && !div_have && !x_hz && !x_trap && !x_dbg_req;
    wire [31:0] div_result;
    wire        div_done;
    div u_div (.clk(clk), .resetn(resetn), .flush(x_trap || w_berr), .start(div_start), .md_op(id_md_op),
               .op_a(rs1_v), .op_b(rs2_v), .result(div_result), .done(div_done));

    // MUL: operands captured when the MUL leaves X, product valid in W
    wire [31:0] mul_result;
    wire [63:0] mul_raw;
    mul u_mul (.clk(clk), .resetn(resetn), .issue(x_adv && x_is_mul), .md_op(id_md_op),
               .op_a(rs1_v), .op_b(rs2_v), .result(mul_result), .raw_product(mul_raw));

    always @(posedge clk) begin
        if (!resetn) begin
            x_mem_issued <= 1'b0; x_redirected <= 1'b0; x_wfi_sleep <= 1'b0; d_req_wait <= 1'b0;
            div_started <= 1'b0; div_have <= 1'b0; div_res_q <= 32'h0;
            bpu_valid <= 1'b0; bpu_pc <= 31'h0; bpu_len32 <= 1'b0; bpu_taken <= 1'b0; bpu_target <= 31'h0;
        end else begin
            if (x_adv || x_trap || w_berr || !x_valid) begin
                x_mem_issued <= 1'b0;
                x_redirected <= 1'b0;
            end else begin
                if (d_req && d_gnt && !amo_rd_req) x_mem_issued <= 1'b1;   // the AMO read beat is tracked by amo_ph
                if (redir_ctl)      x_redirected <= 1'b1;
            end
            x_wfi_sleep <= x_valid && x_wfi_wait && !x_trap;   // x_wfi_wait implies x_is_wfi
            d_req_wait  <= d_req && !d_gnt;
            if (x_adv || x_trap || w_berr || !x_valid) begin
                div_started <= 1'b0; div_have <= 1'b0;
            end else begin
                if (div_start) div_started <= 1'b1;
                if (div_done)  begin div_have <= 1'b1; div_res_q <= div_result; end
            end
            bpu_valid  <= x_adv && (id_is_branch || id_is_jal || y_branch || y_jal);
            bpu_pc     <= use_y_pc ? y_pc[31:1] : x_pc[31:1];
            bpu_len32  <= use_y_pc ? !y_short : !x_is16;
            bpu_taken  <= bypass_eq ? load_taken : act_taken;
            bpu_target <= rel_target[31:1];
        end
    end

    // =========================================================================
    // W
    // =========================================================================
    always @(posedge clk) begin
        if (!resetn) begin
            w_valid <= 1'b0; w_pc <= 32'h0; w_raw <= 32'h0; w_result <= 32'h0; w_rd <= 5'd0;
            w_we <= 1'b0; w_kind <= 2'd0; w_mem <= 1'b0; w_f3 <= 3'd0; w_alo <= 2'd0; w_addr <= 32'h0; w_store <= 1'b0; w_lr <= 1'b0;
        end else if (x_adv) begin
            w_valid  <= 1'b1;
            w_pc     <= x_pc;
            w_raw    <= x_raw;
            w_result <= x_sc ? {31'h0, !x_sc_ok} : x_amo ? amo_old : x_result;
            w_rd     <= id_rd;
            w_we     <= id_rd_we;
            w_kind   <= (id_is_load || x_lr) ? 2'd1 : x_is_mul ? 2'd2 : 2'd0;
            w_mem    <= x_mem_req;
            w_f3     <= id_ls_f3;
            w_alo    <= alu_res[1:0];
            w_addr   <= alu_res;
            w_store  <= x_st_like;
            w_lr     <= x_lr;
        end else if (w_done) begin
            w_valid  <= 1'b0;
        end
    end

    lsu u_lsu_w (.addr_lo(w_alo), .wdata_raw(32'h0), .funct3(w_f3), .is_store(1'b0),
                 .mem_rdata(d_rdata), .mem_wdata(), .mem_wstrb(), .ld_result(ld_result));
    wire [31:0] w_wdata;
    generate if (MUL_FAST_WB != 0) begin : g_fast_wb
        // Match w_kind's update enable and load priority. Hold the select
        // through stalls, and leave w_kind intact for hazards and bypass.
        reg [1:0] mul_sel;
        always @(posedge clk) begin
            if (!resetn) mul_sel <= 2'b00;
            else if (x_adv)
                mul_sel <= (!x_is_mul || id_is_load || x_lr) ? 2'b00 :
                           (id_md_op == `MD_MUL) ? 2'b01 : 2'b10;
        end
        assign w_wdata = ({32{mul_sel[0]}} & mul_raw[31:0]) |
                         ({32{mul_sel[1]}} & mul_raw[63:32]) |
                         ({32{w_kind == 2'd1}} & ld_result) |
                         ({32{w_kind == 2'd0}} & w_result);
    end else begin : g_normal_wb
        assign w_wdata = (w_kind == 2'd1) ? ld_result : (w_kind == 2'd2) ? mul_result : w_result;
    end endgenerate
    assign w_berr = w_valid && w_mem && d_rvalid && d_err_in;
    assign rf_we = w_done && !w_berr && w_we && (w_rd != 5'd0);
    assign rf_wa = w_rd;
    assign rf_wd = w_wdata;

    always @(posedge clk) begin
        if (!resetn) wy_valid_q <= 0;
        else if (x_adv) begin
            wy_valid_q <= y_advance;
            if (y_advance) begin
                wy_pc <= y_pc;
                wy_raw <= y_raw;
                wy_value <= y_result;
                wy_rd <= y_branch ? 5'b0 : y_instr[11:7];
            end
        end else if (w_done) wy_valid_q <= 0;
    end
    assign c1_valid = c_valid && wy_valid;
    assign c1_pc = wy_pc;
    assign c1_insn = wy_raw;
    assign c1_rd = c1_valid ? wy_rd : 0;
    assign c1_wdata = wy_write ? wy_value : 0;
    assign c_valid = w_done && !w_berr;
    assign c_pc    = w_pc;
    assign c_insn  = w_raw;
    assign c_rd    = (w_done && w_we && (w_rd != 5'd0)) ? w_rd : 5'd0;
    assign c_wdata = (w_done && w_we && (w_rd != 5'd0)) ? w_wdata : 32'h0;

    assign t_valid  = x_trap || w_berr;
    assign t_pc     = w_berr ? w_pc : x_pc;
    // synopsys translate_off
    wire [31:0] trap_insn = w_berr ? w_raw : x_instr;   // for trace benches
    // synopsys translate_on
    assign t_cause  = trap_cause;
    assign t_mtval  = trap_mtval;
    assign t_stop   = x_trap && !x_irq && !x_ifault && (x_illegal || x_is_ebreak);   // x_exc implied; not when an IRQ wins
    // the SoC gates the CPU clock while core_wfi is high, so the wake-up must not need a clock edge
    // here: irq_wake_pending (combinational from the interrupt inputs, as in M1A) drops it at once
    wire x_blocked = x_valid && (STALL_PARALLEL != 0 ? block_advance : !x_adv);
    assign dbg_state = {x_blocked, x_trap && x_irq, w_valid};
    // nmi_i / dm_halt_req end the clock gating directly: their pending state is latched in this
    // (gated) clock domain, so a pulse during gated WFI would otherwise never be seen (an NMI pulse
    // was lost and the hart slept forever: coverage-closure repro with soc_icg)
    assign core_wfi = x_wfi_sleep && !irq_wake_pending && !halt_req_in && !((NMI_EN != 0) && nmi_i) &&
                      fetch_idle && !w_valid;
    assign fetch_en = !(x_valid && x_wfi_wait) && !dbg_mode && !x_dbg_enter;   // x_wfi_wait implies x_is_wfi

    // unused decode / fetch outputs in phase 1
    wire _unused = fd_err | fd_err_hi | cdec_illegal;
endmodule
