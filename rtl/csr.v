// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Lint/coverage waivers in this file: owner integration lane, reviewed 2026-11-26.
// =============================================================================
// csr.v — Lab05 RISC-V M-mode Control & Status Register file
// -----------------------------------------------------------------------------
// 內含：
//   * 7 個 RW CSR (mstatus / mie / mtvec / mscratch / mepc / mcause / mip*)
//     [* mip 對外是 read-only；只受硬體 irq + trap entry 控制]
//   * 4 個 RO counter CSR (cycle / cycleh / instret / instreth)
//   * 中斷 pending 邏輯 (irq_pending = ext_pending & MIE & MEIE)
//
// 與 core.v 的介面 (CSR 讀寫一律在 WB state 同一拍完成)：
//   csr_addr/op/wdata/we  → 寫 CSR (op = W/S/C，wdata = rs1 或 zimm)
//   csr_rdata             ← 組合讀 (回 OLD 值，給 rd 寫回)
//   instr_retired         → 每條完成 1 cycle pulse，instret++
//   trap_enter + trap_pc  → 進中斷：mepc <- trap_pc, mcause<-EXT, MPIE<-MIE, MIE<-0
//   trap_exit (mret)      → 退中斷：MIE <- MPIE, MPIE <- 1
//   irq_external_pulse    → BTN1 debounced 上緣，set ext_pending
//   mtvec_o / mepc_o      ← 給 IFU 做 next_pc 用
//   irq_pending           ← 給 core 在 WB 判斷是否要 trap entry
//
// 教學說明：
//   * cycle / instret 是唯讀別名；非法寫入與未實作 CSR 在 core 中產生 trap
//   * 已定義但未配置的 PMP / HPM 槽為 WARL 零；身分 CSR 讀回零
//   * MEIE/MIE/MPIE/MEIP 用 named bit-position (def.vh) 而不是 magic number
//   * mtvec direct mode only (MODE bits 寫入被遮蔽成 0)
//   * mip[11] 是「外部中斷已發生但尚未進 ISR」的硬體 sticky bit；
//     軟體不需要清 (進 trap 時硬體自動清)
// =============================================================================

`include "def.vh"

module csr #(
    parameter RV32A = 0,
    parameter PMP_ENTRIES = 0,
    parameter PMP_GRANULARITY = 0,
    parameter WFI_PULSE_WAKE = 0,
    parameter [31:0] MIMPID = 32'h0001_0300,
    // HSR-CPU-06 non-maskable interrupt. NMI_EN = 0 (default): nmi_i is ignored.
    // A rising edge of nmi_i is latched and taken like an interrupt, but regardless of
    // mstatus.MIE / mie: mepc = interrupted PC, mcause = NMI_CAUSE, entry through mtvec.
    // Further NMIs are held pending until the handler executes mret.
    parameter NMI_EN = 0,
    parameter [31:0] NMI_CAUSE = 32'h8000_0010
) (
    input             clk,
    input             resetn,
    input             wfi_sleep_i,
    input             nmi_i,

    // CSR read port (combinational, ID/EX stage 用)
    input  [11:0]     csr_raddr,
    output reg [31:0] csr_rdata,

    // CSR write port (sync, EX/WB stage 用；可與 raddr 不同)
    input             csr_we,
    input  [11:0]     csr_waddr,
    input  [ 1:0]     csr_op,        // CSR_OP_W/S/C
    input  [31:0]     csr_wdata,     // 直接寫入用 / set 用 mask / clear 用 mask
    input  [31:0]     csr_old_val,   // = ex_wb 階段已 latch 的 OLD 值 (pipeline 用)

    // Counter input
    input             instr_retired, retire_pair, undo_pair,
    input             instr_unretire,   // m1b: an instruction counted when it left X faulted in W (bus error)

    // Trap entry (from core, single-cycle pulse in WB)
    input             trap_enter,
    input  [31:0]     trap_pc,       // pc to save in mepc (next_pc that would have executed)
    input  [31:0]     trap_cause,
    input  [31:0]     trap_mtval,

    // Trap exit (mret)
    input             trap_exit,

    // Debug-mode CSRs / abstract CSR access (ADR-0021; adapted from
    // a first-party design rtl/cpu/csru.v dcsr/dpc/dscratch0, narrowed to RV32).
    input             debug_csr_we,
    input  [11:0]     debug_csr_waddr,
    input  [31:0]     debug_csr_wdata,
    output [31:0]     debug_csr_rdata,
    input             debug_halt_enter,
    input  [31:0]     debug_halt_pc,
    input  [ 2:0]     debug_halt_cause,
    output [31:0]     dpc_o,
    output            dcsr_step_o,
    output            dcsr_stepie_o,
    output            dcsr_ebreakm_o,

    // Trigger CSRs (ADR-0022; storage/matching lives in trigger.v)
    input  [31:0]     trigger_csr_rdata,
    input  [31:0]     trigger_debug_csr_rdata,
    output            trigger_csr_we,
    output [11:0]     trigger_csr_waddr,
    output [31:0]     trigger_csr_wdata,
    output            trigger_debug_csr_we,
    output [11:0]     trigger_debug_csr_waddr,
    output [31:0]     trigger_debug_csr_wdata,

    // External IRQ source (single-cycle pulse from debouncer)
    input             irq_external_pulse,

    // CLINT interrupt sources (level, CLINT-sourced; ADR-0019). 0 if no CLINT wired.
    input             mtip,             // mip[7]: mtime >= mtimecmp
    input             msip,             // mip[3]: software interrupt

    // PLIC external interrupt (level, ADR-0020). 0 if no PLIC; legacy irq_external_pulse still ORs in.
    input             meip,             // mip[11] level source (PLIC.meip_o)

    // To IFU / core
    output [31:0]     mtvec_o,
    output [31:0]     mepc_o,
    output            irq_pending,
    output            irq_wake_pending,
    output [31:0]     irq_cause,        // priority-encoded interrupt mcause (MEI>MSI>MTI)

    // PMP CSRs (ADR-0024). Flattened as 8 entries so PMP_ENTRIES=0/4/8 can share ports.
    output [32*8-1:0] pmp_addr_o,
    output [ 8*8-1:0] pmp_cfg_o
);

    // -------------------------------------------------------------------------
    // 1. CSR register storage
    // -------------------------------------------------------------------------
    reg        mie_meie;        // mie[11]
    reg        mie_mtie;        // mie[7]  (ADR-0019)
    reg        mie_msie;        // mie[3]  (ADR-0019)
    reg        mstatus_mie;     // mstatus[3]
    reg        mstatus_mpie;    // mstatus[7]
    localparam [1:0] mstatus_mpp = 2'b11;  // mstatus[12:11] read-only WARL=M (M-only hart; ADR-0015)
    reg [31:2] mtvec_base;      // mtvec[31:2] (MODE 永遠 0)
    reg [31:0] mscratch;
    reg [31:0] mepc_reg;
    reg [31:0] mcause_reg;
    reg [31:0] mtval_reg;
    reg        ext_pending;     // mip[11], hardware managed
    reg [31:0] dpc_reg;
    reg [31:0] dscratch0_reg, dscratch1_reg;
    reg        dcsr_step_reg, dcsr_stepie_reg;
    reg        dcsr_ebreakm_reg;
    reg [ 2:0] dcsr_cause_reg;
    reg [ 7:0] pmpcfg_r [0:7];
    reg [31:0] pmpaddr_r [0:7];

    // Counters
    reg [63:0] cycle_cnt;
    reg [63:0] instret_cnt;
    reg [2:0] mcountinhibit;

    reg [31:0] new_val;
    integer pmp_i;

    // PMP configuration is WARL: reserved bits read zero and W without R
    // is mapped to no permissions, matching the reference implementation.
    function [7:0] pmpcfg_warl;
        input [7:0] value;
        begin
            pmpcfg_warl = {value[7], 2'b00,
                           ((PMP_GRANULARITY >= 1 && value[4:3] == 2'b10) ? 2'b00 : value[4:3]), value[2],
                           (value[1] & value[0]), value[0]};
        end
    endfunction

    // Preserve underlying bits across mode changes; expose the effective address
    // required by Privileged Spec 3.7.1 for CSR reads and PMP matching.
    // Effective pmpaddr value per Privileged Spec 3.7.1 (granularity G), one per entry.
    // Continuous logic instead of a function: Verilator 5.040 V3Gate assertion (ERRATA-0026).
    localparam [31:0] PMP_GMASK = (32'h1 << PMP_GRANULARITY) - 32'h1;
    wire [31:0] pmpa_eff [0:7];
    genvar pmp_e;
    generate
        for (pmp_e = 0; pmp_e < 8; pmp_e = pmp_e + 1) begin : g_pmpa_eff
            assign pmpa_eff[pmp_e] = (pmpcfg_r[pmp_e][4:3] == 2'b11) ?
                                     ((PMP_GRANULARITY >= 2) ? (pmpaddr_r[pmp_e] | (PMP_GMASK >> 1)) : pmpaddr_r[pmp_e]) :
                                     (pmpaddr_r[pmp_e] & ~PMP_GMASK);
        end
    endgenerate

    generate if ((PMP_GRANULARITY < 0) || (PMP_GRANULARITY > 10)) begin : gen_bad_pmp_granularity
        $error("csr: PMP_GRANULARITY must be 0 to 10 (got %0d)", PMP_GRANULARITY);
    end endgenerate

    function pmpaddr_locked;
        input [2:0] idx;
        begin
            pmpaddr_locked = pmpcfg_r[idx][7];
            if ((idx < 7) && (idx + 1 < PMP_ENTRIES))
                pmpaddr_locked = pmpaddr_locked ||
                    (pmpcfg_r[idx + 1][7] && pmpcfg_r[idx + 1][4:3] == 2'b01);
        end
    endfunction

    generate if ((PMP_ENTRIES != 0) && (PMP_ENTRIES != 4) && (PMP_ENTRIES != 8)) begin : gen_bad_pmp_entries
        // Elaboration-time error for unsupported configurations (ADR-0024: 0, 4 or 8).
        $error("csr: PMP_ENTRIES must be 0, 4 or 8 (got %0d)", PMP_ENTRIES);
    end endgenerate

    function is_trigger_csr;
        input [11:0] addr;
        begin
            is_trigger_csr = (addr == `CSR_TSELECT) ||
                             (addr == `CSR_TDATA1)  ||
                             (addr == `CSR_TDATA2)  ||
                             (addr == `CSR_TINFO);
        end
    endfunction

    function is_pmpcfg_csr;
        input [11:0] addr;
        begin
            is_pmpcfg_csr = (PMP_ENTRIES != 0) &&
                            ((addr == `CSR_PMPCFG0) ||
                             ((PMP_ENTRIES > 4) && (addr == `CSR_PMPCFG1)));
        end
    endfunction

    function is_pmpaddr_csr;
        input [11:0] addr;
        begin
            is_pmpaddr_csr = (PMP_ENTRIES != 0) &&
                             (addr >= `CSR_PMPADDR0) &&
                             (addr < (`CSR_PMPADDR0 + PMP_ENTRIES));
        end
    endfunction

    // PMP entry index of a pmpaddr CSR address (pmpaddr0..7 = 0x3B0..0x3B7). Plain
    // wires instead of a function: Verilator 5.040 hits an internal V3Gate assertion
    // on the function form (ERRATA-0026).
    wire [2:0] pmp_idx_raddr   = csr_raddr[2:0];
    wire [2:0] pmp_idx_waddr   = csr_waddr[2:0];
    wire [2:0] pmp_idx_dbg_w   = debug_csr_waddr[2:0];

    // v1.2: packed pmpcfg words as continuous assigns. The former pmpcfg-read
    // function read module state that is not a function argument, which @* /
    // continuous-assign sensitivity does not see (sim/synth mismatch risk).
    wire [31:0] pmpcfg_word0 = {pmpcfg_r[3], pmpcfg_r[2], pmpcfg_r[1], pmpcfg_r[0]};
    wire [31:0] pmpcfg_word1 = {pmpcfg_r[7], pmpcfg_r[6], pmpcfg_r[5], pmpcfg_r[4]};

    // -------------------------------------------------------------------------
    // 2. Read mux (組合)
    //   已定義的常數零 CSR 由 default 回 0；未實作位址由 core 判為 illegal
    // -------------------------------------------------------------------------
    // mstatus layout: [31:8]=0, [7]=MPIE, [6:4]=0, [3]=MIE, [2:0]=0
    wire [31:0] mstatus_val = {19'b0, mstatus_mpp, 3'b0, mstatus_mpie, 3'b0, mstatus_mie, 3'b0};
    // mie/mip layout: [11]=MEIE/MEIP, [7]=MTIE/MTIP, [3]=MSIE/MSIP (ADR-0019)
    wire [31:0] mie_val     = {20'b0, mie_meie, 3'b0, mie_mtie, 3'b0, mie_msie, 3'b0};
    wire ext_irq_visible = ext_pending | meip |
                           ((WFI_PULSE_WAKE != 0) && wfi_sleep_i && irq_external_pulse);
    wire [31:0] mip_val     = {20'b0, ext_irq_visible, 3'b0, mtip, 3'b0, msip, 3'b0};
    wire [31:0] mtvec_val   = {mtvec_base, 2'b00};
    wire [31:0] mtval_val   = mtval_reg;
    // M1A A2 (ADR-0026): + misa.B (bit1) — Zba+Zbb+Zbs ratified as B; Spike --priv=m parity = 0x40001106
    localparam [25:0] MISA_EXT_BASE = (26'h1 << 8) | (26'h1 << 12) | (26'h1 << 2) | (26'h1 << 1);
    wire [31:0] misa_val    = {2'b01, 4'b0, (MISA_EXT_BASE | ((RV32A != 0) ? 26'h1 : 26'h0))};
    wire [31:0] dcsr_val    = {4'h4, 12'h0, dcsr_ebreakm_reg, 3'h0, dcsr_stepie_reg, 2'b0,
                               dcsr_cause_reg, 3'h0, dcsr_step_reg, 2'b11};

    // v1.2: debug-module CSR read mux as always @* (was a function called from a
    // continuous assign that read CSR state outside its argument list -> stale reads
    // in simulation when only the CSR value changed).
    reg [31:0] debug_csr_rdata_r;
    always @* begin
            case (debug_csr_waddr)
                `CSR_MSTATUS : debug_csr_rdata_r = mstatus_val;
                `CSR_MISA    : debug_csr_rdata_r = misa_val;
                12'hf13      : debug_csr_rdata_r = MIMPID;
                `CSR_MIE     : debug_csr_rdata_r = mie_val;
                `CSR_MTVEC   : debug_csr_rdata_r = mtvec_val;
                `CSR_MSCRATCH: debug_csr_rdata_r = mscratch;
                `CSR_MEPC    : debug_csr_rdata_r = mepc_reg;
                `CSR_MCAUSE  : debug_csr_rdata_r = mcause_reg;
                `CSR_MTVAL   : debug_csr_rdata_r = mtval_val;
                `CSR_MIP     : debug_csr_rdata_r = mip_val;
                `CSR_CYCLE   : debug_csr_rdata_r = cycle_cnt[31:0];
                `CSR_CYCLEH  : debug_csr_rdata_r = cycle_cnt[63:32];
                `CSR_INSTRET : debug_csr_rdata_r = instret_cnt[31:0];
                `CSR_INSTRETH: debug_csr_rdata_r = instret_cnt[63:32];
                `CSR_DCSR    : debug_csr_rdata_r = dcsr_val;
                `CSR_DPC     : debug_csr_rdata_r = dpc_reg;
                `CSR_DSCRATCH0: debug_csr_rdata_r = dscratch0_reg;
                `CSR_DSCRATCH1: debug_csr_rdata_r = dscratch1_reg;
                `CSR_PMPCFG0 : debug_csr_rdata_r = is_pmpcfg_csr(debug_csr_waddr) ? pmpcfg_word0 : 32'h0;
                `CSR_PMPCFG1 : debug_csr_rdata_r = is_pmpcfg_csr(debug_csr_waddr) ? pmpcfg_word1 : 32'h0;
                `CSR_PMPADDR0,
                `CSR_PMPADDR1,
                `CSR_PMPADDR2,
                `CSR_PMPADDR3,
                `CSR_PMPADDR4,
                `CSR_PMPADDR5,
                `CSR_PMPADDR6,
                `CSR_PMPADDR7: debug_csr_rdata_r = is_pmpaddr_csr(debug_csr_waddr) ?
                                                pmpa_eff[pmp_idx_dbg_w] : 32'h0;
                `CSR_TSELECT,
                `CSR_TDATA1,
                `CSR_TDATA2,
                `CSR_TINFO   : debug_csr_rdata_r = trigger_debug_csr_rdata;
                default      : debug_csr_rdata_r = 32'h0;
            endcase
    end

    always @* begin
        case (csr_raddr)
            `CSR_MSTATUS : csr_rdata = mstatus_val;
            `CSR_MISA    : csr_rdata = misa_val;
            12'hf13      : csr_rdata = MIMPID;
            `CSR_MIE     : csr_rdata = mie_val;
            `CSR_MTVEC   : csr_rdata = mtvec_val;
            `CSR_MSCRATCH: csr_rdata = mscratch;
            `CSR_MEPC    : csr_rdata = mepc_reg;
            `CSR_MCAUSE  : csr_rdata = mcause_reg;
            `CSR_MTVAL   : csr_rdata = mtval_val;
            `CSR_MIP     : csr_rdata = mip_val;
            12'hb00       : csr_rdata = cycle_cnt[31:0];
            12'hb80       : csr_rdata = cycle_cnt[63:32];
            12'hb02       : csr_rdata = instret_cnt[31:0];
            12'hb82       : csr_rdata = instret_cnt[63:32];
            12'h320       : csr_rdata = {29'b0, mcountinhibit};
            `CSR_CYCLE   : csr_rdata = cycle_cnt[31:0];
            `CSR_CYCLEH  : csr_rdata = cycle_cnt[63:32];
            `CSR_INSTRET : csr_rdata = instret_cnt[31:0];
            `CSR_INSTRETH: csr_rdata = instret_cnt[63:32];
            `CSR_DCSR    : csr_rdata = dcsr_val;
            `CSR_DPC     : csr_rdata = dpc_reg;
            `CSR_DSCRATCH0: csr_rdata = dscratch0_reg;
            `CSR_DSCRATCH1: csr_rdata = dscratch1_reg;
            `CSR_PMPCFG0 : csr_rdata = is_pmpcfg_csr(csr_raddr) ? pmpcfg_word0 : 32'h0;
            `CSR_PMPCFG1 : csr_rdata = is_pmpcfg_csr(csr_raddr) ? pmpcfg_word1 : 32'h0;
            `CSR_PMPADDR0,
            `CSR_PMPADDR1,
            `CSR_PMPADDR2,
            `CSR_PMPADDR3,
            `CSR_PMPADDR4,
            `CSR_PMPADDR5,
            `CSR_PMPADDR6,
            `CSR_PMPADDR7: csr_rdata = is_pmpaddr_csr(csr_raddr) ?
                                       pmpa_eff[pmp_idx_raddr] : 32'h0;
            `CSR_TSELECT,
            `CSR_TDATA1,
            `CSR_TDATA2,
            `CSR_TINFO   : csr_rdata = trigger_csr_rdata;
            default      : csr_rdata = 32'h0;
        endcase
        // m1b reads and writes a CSR in X with the same instruction: no write-to-read bypass (M1A
        // v1.x had one for its EX-read / WB-write pipeline; here it would return the instruction's
        // own new value and close a combinational loop). Removed as dead code (coverage closure).
    end

    // -------------------------------------------------------------------------
    // 3. Compute "next value" for whichever CSR is being written this cycle
    //    (CSRRW/RS/RC 對任何 CSR 行為一致，只是 set/clear/swap 差異)
    // -------------------------------------------------------------------------
    always @* begin
        case (csr_op)
            `CSR_OP_W : new_val = csr_wdata;
            `CSR_OP_S : new_val = csr_old_val | csr_wdata;
            `CSR_OP_C : new_val = csr_old_val & ~csr_wdata;
            default   : new_val = csr_old_val;
        endcase
    end

    assign trigger_csr_we      = csr_we && is_trigger_csr(csr_waddr);
    assign trigger_csr_waddr   = csr_waddr;
    assign trigger_csr_wdata   = new_val;
    assign trigger_debug_csr_we    = debug_csr_we && is_trigger_csr(debug_csr_waddr);
    assign trigger_debug_csr_waddr = debug_csr_waddr;
    assign trigger_debug_csr_wdata = debug_csr_wdata;

    // -------------------------------------------------------------------------
    // 4. Sync write logic (CSR* 指令、trap 進入/退出、counter increment)
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (!resetn) begin
            mie_meie     <= 1'b0;
            mie_mtie     <= 1'b0;          // ADR-0019
            mie_msie     <= 1'b0;          // ADR-0019
            mstatus_mie  <= 1'b0;          // 重置時 IRQ 關閉，要靠軟體開
            mstatus_mpie <= 1'b0;
            mtvec_base   <= 30'b0;
            mscratch     <= 32'b0;
            mepc_reg     <= 32'b0;
            mcause_reg   <= 32'b0;
            mtval_reg    <= 32'b0;
            ext_pending  <= 1'b0;
            dpc_reg      <= 32'b0;
            dscratch0_reg <= 32'b0;
            dscratch1_reg <= 32'b0;
            dcsr_stepie_reg <= 1'b0;
            dcsr_step_reg <= 1'b0;
            dcsr_ebreakm_reg <= 1'b0;
            dcsr_cause_reg <= 3'b0;
            cycle_cnt    <= 64'b0;
            instret_cnt  <= 64'b0;
            mcountinhibit <= 3'b0;
            for (pmp_i = 0; pmp_i < 8; pmp_i = pmp_i + 1) begin
                pmpcfg_r[pmp_i]  <= 8'h00;
                pmpaddr_r[pmp_i] <= 32'h0;
            end
        end else begin
            // 4.1 cycle 永遠 +1 (CSR write 不影響)
            if (!mcountinhibit[0]) cycle_cnt <= cycle_cnt + 1'b1;

            // 4.2 instret 在每條完成 +1
            if (instr_retired && !mcountinhibit[2])
                instret_cnt <= instret_cnt + (retire_pair ? 64'd2 : 64'd1);
            else if (instr_unretire && !mcountinhibit[2])
                instret_cnt <= instret_cnt - (undo_pair ? 64'd2 : 64'd1);

            // 4.3 軟體 CSR 寫入 (CSR* 指令)
            //     只 patch 對應位址的 register；RO 位址寫入忽略
            if (csr_we) begin
                case (csr_waddr)
                    12'hb00: cycle_cnt[31:0] <= new_val;
                    12'hb80: cycle_cnt[63:32] <= new_val;
                    12'hb02: instret_cnt[31:0] <= new_val;
                    12'hb82: instret_cnt[63:32] <= new_val;
                    12'h320: mcountinhibit <= new_val[2:0] & 3'b101;
                    `CSR_MSTATUS : begin
                        mstatus_mie  <= new_val[`MSTATUS_MIE_BIT];
                        mstatus_mpie <= new_val[`MSTATUS_MPIE_BIT];
                        // mstatus.MPP is read-only WARL=M (M-only hart, ADR-0015): write ignored
                    end
                    `CSR_MIE     : begin
                        mie_meie <= new_val[`MIE_MEIE_BIT];
                        mie_mtie <= new_val[`MIE_MTIE_BIT];   // ADR-0019
                        mie_msie <= new_val[`MIE_MSIE_BIT];   // ADR-0019
                    end
                    `CSR_MTVEC   : mtvec_base  <= new_val[31:2];
                    `CSR_MSCRATCH: mscratch    <= new_val;
                    `CSR_MEPC    : mepc_reg    <= {new_val[31:1], 1'b0};
                    `CSR_MCAUSE  : mcause_reg  <= new_val;
                    `CSR_MTVAL   : mtval_reg   <= new_val;
                    `CSR_PMPCFG0: if (PMP_ENTRIES != 0) begin
                        for (pmp_i = 0; pmp_i < 4; pmp_i = pmp_i + 1)
                            if (!pmpcfg_r[pmp_i][7])
                                pmpcfg_r[pmp_i] <= pmpcfg_warl(new_val[pmp_i*8 +: 8]);
                    end
                    `CSR_PMPCFG1: if (PMP_ENTRIES > 4) begin
                        for (pmp_i = 0; pmp_i < 4; pmp_i = pmp_i + 1)
                            if (!pmpcfg_r[pmp_i + 4][7])
                                pmpcfg_r[pmp_i + 4] <= pmpcfg_warl(new_val[pmp_i*8 +: 8]);
                    end
                    `CSR_PMPADDR0,
                    `CSR_PMPADDR1,
                    `CSR_PMPADDR2,
                    `CSR_PMPADDR3,
                    `CSR_PMPADDR4,
                    `CSR_PMPADDR5,
                    `CSR_PMPADDR6,
                    `CSR_PMPADDR7: if (is_pmpaddr_csr(csr_waddr) &&
                                       !pmpaddr_locked(pmp_idx_waddr)) begin
                        pmpaddr_r[pmp_idx_waddr] <= new_val;
                    end
                    // dcsr / dpc / dscratch: an M-mode CSR instruction on them is illegal in m1b (no
                    // program buffer); the debugger writes them through debug_csr_* below.
                    // 其他 (MIP / counters / unknown) 忽略
                    /* verilator coverage_off */ // waiver: CS-COV-1: writes to unlisted or read-only CSR addresses trap before reaching here; unreachable for legal traffic
                    default      : ;
                    // verilator coverage_on
                endcase
            end

            if (debug_csr_we) begin
                case (debug_csr_waddr)
                    `CSR_MSTATUS : begin
                        mstatus_mie  <= debug_csr_wdata[`MSTATUS_MIE_BIT];
                        mstatus_mpie <= debug_csr_wdata[`MSTATUS_MPIE_BIT];
                    end
                    `CSR_MIE     : begin
                        mie_meie <= debug_csr_wdata[`MIE_MEIE_BIT];
                        mie_mtie <= debug_csr_wdata[`MIE_MTIE_BIT];
                        mie_msie <= debug_csr_wdata[`MIE_MSIE_BIT];
                    end
                    `CSR_MTVEC   : mtvec_base  <= debug_csr_wdata[31:2];
                    `CSR_MSCRATCH: mscratch    <= debug_csr_wdata;
                    `CSR_MEPC    : mepc_reg    <= {debug_csr_wdata[31:1], 1'b0};
                    `CSR_MCAUSE  : mcause_reg  <= debug_csr_wdata;
                    `CSR_MTVAL   : mtval_reg   <= debug_csr_wdata;
                    `CSR_DPC     : dpc_reg     <= {debug_csr_wdata[31:1], 1'b0};
                    `CSR_DSCRATCH0: dscratch0_reg <= debug_csr_wdata;
                    `CSR_DSCRATCH1: dscratch1_reg <= debug_csr_wdata;
                    `CSR_PMPCFG0: if (PMP_ENTRIES != 0) begin
                        for (pmp_i = 0; pmp_i < 4; pmp_i = pmp_i + 1)
                            if (!pmpcfg_r[pmp_i][7])
                                pmpcfg_r[pmp_i] <= pmpcfg_warl(debug_csr_wdata[pmp_i*8 +: 8]);
                    end
                    `CSR_PMPCFG1: if (PMP_ENTRIES > 4) begin
                        for (pmp_i = 0; pmp_i < 4; pmp_i = pmp_i + 1)
                            if (!pmpcfg_r[pmp_i + 4][7])
                                pmpcfg_r[pmp_i + 4] <= pmpcfg_warl(debug_csr_wdata[pmp_i*8 +: 8]);
                    end
                    `CSR_PMPADDR0,
                    `CSR_PMPADDR1,
                    `CSR_PMPADDR2,
                    `CSR_PMPADDR3,
                    `CSR_PMPADDR4,
                    `CSR_PMPADDR5,
                    `CSR_PMPADDR6,
                    `CSR_PMPADDR7: if (is_pmpaddr_csr(debug_csr_waddr) &&
                                       !pmpaddr_locked(pmp_idx_dbg_w)) begin
                        pmpaddr_r[pmp_idx_dbg_w] <= debug_csr_wdata;
                    end
                    `CSR_DCSR    : begin
                        dcsr_ebreakm_reg <= debug_csr_wdata[15];
                        dcsr_cause_reg   <= debug_csr_wdata[8:6];
                        dcsr_step_reg    <= debug_csr_wdata[2];
                        dcsr_stepie_reg  <= debug_csr_wdata[11];
                    end
                    default: ;
                endcase
            end

            // 4.4 硬體 trap entry / exit
            //     core.v 保證 trap_enter / trap_exit / csr_we 三者互斥；
            //     不過 trap_enter 在源碼順序上放在 csr_we 後面，
            //     就算同 cycle 都 fire 也是 trap_enter 路徑的 NBA 寫贏。
            if (trap_enter) begin
                mepc_reg     <= trap_pc;
                mcause_reg   <= trap_cause;
                mtval_reg    <= trap_mtval;
                mstatus_mpie <= mstatus_mie;
                mstatus_mie  <= 1'b0;
            end else if (trap_exit) begin
                mstatus_mie  <= mstatus_mpie;
                mstatus_mpie <= 1'b1;            // spec: MPIE <- 1 after mret
            end

            if (debug_halt_enter) begin
                dpc_reg         <= {debug_halt_pc[31:1], 1'b0};
                dcsr_cause_reg  <= debug_halt_cause;
            end

            // 4.5 ext_pending 三優先級邏輯 (trap_enter > pulse > hold)
            //     - trap_enter → clear (hardware ack)
            //     - 新 pulse 進來且沒有同拍 trap_enter → set
            //     - 其他保持
            //     寫成一條 mux 而不是兩個 if，邏輯 + timing 都比較乾淨
            ext_pending <=
                trap_enter         ? 1'b0 :
                irq_external_pulse ? 1'b1 :
                                     ext_pending;
        end
    end

    // -------------------------------------------------------------------------
    // 5. 輸出
    // -------------------------------------------------------------------------
    assign mtvec_o     = mtvec_val;
    assign mepc_o      = mepc_reg;
    assign dpc_o       = dpc_reg;
    assign dcsr_step_o = dcsr_step_reg;
    assign dcsr_stepie_o = dcsr_stepie_reg;
    assign dcsr_ebreakm_o = dcsr_ebreakm_reg;
    assign debug_csr_rdata = debug_csr_rdata_r;
    genvar pmp_g;
    generate
        for (pmp_g = 0; pmp_g < 8; pmp_g = pmp_g + 1) begin : g_pmp_flatten
            assign pmp_cfg_o[pmp_g*8 +: 8] = ((PMP_ENTRIES != 0) && (pmp_g < PMP_ENTRIES)) ?
                                             pmpcfg_r[pmp_g] : 8'h00;
            assign pmp_addr_o[pmp_g*32 +: 32] = ((PMP_ENTRIES != 0) && (pmp_g < PMP_ENTRIES)) ?
                                                pmpa_eff[pmp_g] : 32'h0;
        end
    endgenerate

    // Interrupt arbitration (ADR-0019). mip[3,7,11] are CLINT/ext-sourced (RO to CSR
    // writes); only mie + mstatus.MIE gate delivery. Priority MEI > MSI > MTI (priv spec).
    wire irq_mei = ext_irq_visible & mie_meie;  // M external: legacy pulse-sticky OR PLIC level (ADR-0020)
    wire irq_msi = msip        & mie_msie;   // M software
    wire irq_mti = mtip        & mie_mtie;   // M timer (lowest)
    // NMI (HSR-CPU-06): edge latch, one level deep, masked from entry until mret.
    wire nmi_in = (NMI_EN != 0) ? nmi_i : 1'b0;      // a floating nmi_i is harmless when NMI_EN = 0
    reg  nmi_q, nmi_pend_q, nmi_mask_q;
    wire nmi_take = trap_enter && (trap_cause == NMI_CAUSE) && nmi_pend_q && !nmi_mask_q;
    always @(posedge clk) begin
        if (!resetn) begin
            nmi_q <= 1'b0; nmi_pend_q <= 1'b0; nmi_mask_q <= 1'b0;
        end else begin
            nmi_q <= nmi_in;
            if (nmi_in && !nmi_q)  nmi_pend_q <= 1'b1;
            else if (nmi_take)     nmi_pend_q <= 1'b0;
            if (nmi_take)          nmi_mask_q <= 1'b1;
            else if (trap_exit)    nmi_mask_q <= 1'b0;
        end
    end
    wire irq_nmi = (NMI_EN != 0) && nmi_pend_q && !nmi_mask_q;

    assign irq_wake_pending = irq_mei | irq_msi | irq_mti | irq_nmi;
    assign irq_pending = ((irq_mei | irq_msi | irq_mti) & mstatus_mie) | irq_nmi;
    assign irq_cause   = irq_nmi ? NMI_CAUSE         :
                         irq_mei ? `MCAUSE_EXT_IRQ   :
                         irq_msi ? `MCAUSE_MSW_IRQ   :
                                   `MCAUSE_TIMER_IRQ;

endmodule
