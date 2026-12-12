// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// soc_sysctl.v -- SoC control block, APB4 slot 7 (0x1000_7000)
// -----------------------------------------------------------------------------
// 0x000 RST_CAUSE   [0] POR/pin  [1] watchdog  [2] debugger ndmreset  [3] safety error (W1C)
// 0x004 BERR_STAT   [0] VALID (W1C)  [1] WRITE  [2] FETCH  [3] OVERFLOW (W1C)
//                   [5:4] RESP (2 = SLVERR, 3 = DECERR)
// 0x008 BERR_ADDR   address of the first failing bus access (held while VALID)
// 0x00C BERR_IE     [0] enable bus-error interrupt (PLIC source 8)
// 0x010 WFI_CG_EN [0] gate the CPU clock while idle (reset 0)
// 0x014 SAFETY_CTRL [0] MAJOR_RST_EN: master enable of the system-reset reaction (reset 1)
//                   [4] DBG_IS_ERR: debug activity raises safety_evt[7] (reset 0, HSR-DBG-03)
//                   [31] LOCK, one-shot (HSR-SYS-03): once 1, SAFETY_CTRL, ECC_CTRL,
//                        SAFETY_EVT_EN, SAFETY_INJ, SAFETY_IE, SAFETY_NMI_EN and SCRUB_CTRL are read-only and
//                        error injection is forced off until the next system reset.
// 0x018 SAFETY_STAT [7:0] safety_evt flags 7..0: [0] LOCKSTEP_ERR [1] ECC_UE [2] bus parity
//                        [3] XIP [4] watchdog [5] secure [6] I-cache [7] system integrity
//                        (W1C, POR domain: they survive the reset they cause)
//                   [31:24] safety_evt flags 15..8: [24] GPIO [25] Timer, rest reserved (W1C)
//                   [8] lockstep comparison active  [9] lockstep present  [10] ECC present
//                   [11] NMI present  [12] scrubber present  [13] precise bus-error faults present
//                   [18:16] detail of [7] (W1C, POR domain): [16] debug activity seen,
//                        [17] test mode seen, [18] external safety request seen
// 0x01C LOCKSTEP_TEST  write [0]=1: one self-test pulse (flips one compared bit);
//                   write [1]=1: clear the lockstep checker's error flag
// 0x020 ECC_STAT    [0] CE seen (W1C)  [1] UE seen (W1C)  [2] last error in SRAM (0 = ROM)
// 0x024 ECC_ADDR    byte offset of the last ECC error inside its memory
// 0x028 ECC_CNT     corrected-error counter, 16 bit saturating; any write clears it
// 0x02C ECC_CTRL    [1:0] SRAM error injection (1 = one bit, 2 = two bits on each write)
//                   [8] corrected-error interrupt enable (PLIC source 8)
// 0x030 SAFETY_EVT_EN [15:0] per safety_evt bit: reaction = system reset (with MAJOR_RST_EN).
//                   Reset 0xFFFF.
// 0x03C SAFETY_NMI_EN [15:0] per safety_evt bit: reaction = NMI to the core (HSR-CPU-06;
//                   needs the SAFETY_NMI build, otherwise no effect). Reset 0x00.
//                   Neither bit set: the event only sets its flag and safety_err_o.
// 0x050 SCRUB_CTRL  [0] enable the memory scrubber  [11:8] interval: one word every
//                   2^(n+4) clocks (HSR-MEM-05). Reset 0.
// 0x054 SCRUB_STAT  [15:0] completed SRAM scrub passes (wraps), read-only
// 0x058 WDT_CAUSE   [4:0] read-only mirror of apb_wdt wdt_cause_o {cnterr, clkstop, sequence,
//                   window, timeout}; latched in the WDT's POR domain, cleared by WDT FAILCLR.
//                   0 when the watchdog is not the SAFETY=1 build.
// 0x034 SAFETY_INJ  [15:0] self-test injection request per safety_evt source (level, driven to
//                   the source block; [0] and [1] are unused: lockstep uses LOCKSTEP_TEST,
//                   memory ECC uses ECC_CTRL). Forced to 0 while locked. Reset 0.
// 0x038 SAFETY_IE   [15:0] per safety_evt flag: interrupt on PLIC source 10 while the flag is
//                   set (for non-fatal handling). Reset 0.
// Major safety errors = lockstep mismatch, uncorrectable memory error. Minor = corrected
// memory error. Registers 0x014..0x02C read 0 / ignore writes for absent features.
// 0xFFC IPID        0x5359_0101 ("SY", v1.1: safety registers 0x030..0x054)
//
// Why: the frozen M1A core has no bus-error input, so AXI SLVERR/DECERR cannot
// raise a precise access fault. This block records the first error and raises
// an interrupt (imprecise reporting) until a core revision adds precise faults.
// =============================================================================
module soc_sysctl (
    input  wire        pclk,
    input  wire        presetn,      // system reset
    input  wire        pclken,
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    input  wire [3:0]  pstrb,
    output reg  [31:0] prdata,
    output wire        pready,
    output wire        pslverr,
    // reset cause from soc_rstgen (POR-domain register) and its clear strobe
    input  wire [3:0]  rst_cause_i,
    output wire [3:0]  rst_cause_clr_o,
    // safety (lockstep / memory ECC)
    input  wire        has_lockstep_i,
    input  wire        has_ecc_i,
    input  wire [15:0] safety_flags_i,       // POR domain, one per safety_evt bit
    output wire [15:0] safety_flags_clr_o,
    input  wire [2:0]  sys_flags_i,          // POR domain: [0] debug [1] test mode [2] external request
    output wire [2:0]  sys_flags_clr_o,
    input  wire        has_nmi_i,
    input  wire        has_scrub_i,
    input  wire [4:0]  wdt_cause_i,          // apb_wdt wdt_cause_o (POR domain, cleared by the WDT's FAILCLR)
    input  wire        has_buserr_i,         // precise bus-error access faults built (BUS_ERR_EN)
    output reg         dbg_is_err_o,
    output reg  [15:0] safety_evt_en_o,
    output reg  [15:0] safety_nmi_en_o,
    output wire        safety_cfg_lock_o,    // for other blocks' lockable safety configuration
    output wire [15:0] safety_inj_o,         // self-test injection requests, one per safety_evt source
    output wire        safety_irq_o,         // PLIC source 10
    output reg         scrub_en_o,
    output reg  [3:0]  scrub_exp_o,
    input  wire        scrub_pass_i,         // pulse
    input  wire        lockstep_cmp_en_i,
    output wire        lockstep_selftest_o,
    output wire        lockstep_err_clr_o,
    output reg         major_rst_en_o,
    input  wire        ecc_ce_i,             // pulse
    input  wire        ecc_ue_i,             // pulse
    input  wire        ecc_src_sram_i,       // valid with ecc_ce_i / ecc_ue_i
    input  wire [31:0] ecc_addr_i,
    output wire [1:0]  ecc_inject_o,
    // bus error event (one-cycle pulse)
    input  wire        berr_i,
    input  wire        berr_multi_i,
    input  wire [31:0] berr_addr_i,
    input  wire        berr_write_i,
    input  wire        berr_fetch_i,
    input  wire [1:0]  berr_resp_i,
    output wire        irq_o,
    output reg         wfi_cg_en_o
);
    assign pready  = 1'b1;
    assign pslverr = 1'b0;

    wire wr = psel && penable && pwrite && pclken;
    wire [9:0] widx = paddr[11:2];

    reg        v_q, ovf_q, wr_q, fetch_q, ie_q;
    reg [1:0]  resp_q;
    reg [31:0] addr_q;

    assign rst_cause_clr_o = (wr && widx == 10'h000 && pstrb[0]) ? pwdata[3:0] : 4'b0000;

    reg        ctrl_lock_q, ecc_ce_q, ecc_ue_q, ecc_src_q, ecc_ie_q;
    reg [31:0] ecc_addr_q;
    reg [15:0] ecc_cnt_q;
    reg [1:0]  ecc_inject_q;
    reg [15:0] scrub_pass_q;
    assign ecc_inject_o        = ctrl_lock_q ? 2'b00 : ecc_inject_q;   // no injection once locked
    assign safety_cfg_lock_o   = ctrl_lock_q;
    reg [15:0] safety_inj_q, safety_ie_q;
    assign safety_inj_o        = ctrl_lock_q ? 16'h0000 : safety_inj_q;
    assign safety_irq_o        = |(safety_flags_i & safety_ie_q);
    assign safety_flags_clr_o  = {(wr && widx == 10'h006 && pstrb[3]) ? pwdata[31:24] : 8'h00,
                                  (wr && widx == 10'h006 && pstrb[0]) ? pwdata[7:0]   : 8'h00};
    assign sys_flags_clr_o     = (wr && widx == 10'h006 && pstrb[2]) ? pwdata[18:16] : 3'b000;
    assign lockstep_selftest_o = wr && widx == 10'h007 && pstrb[0] && pwdata[0];
    assign lockstep_err_clr_o  = wr && widx == 10'h007 && pstrb[0] && pwdata[1];

    always @(*) begin
        prdata = 32'h0;
        case (widx)
            10'h000: prdata = {28'h0, rst_cause_i};
            10'h001: prdata = {26'h0, resp_q, ovf_q, fetch_q, wr_q, v_q};
            10'h002: prdata = addr_q;
            10'h003: prdata = {31'h0, ie_q};
            10'h004: prdata = {31'h0, wfi_cg_en_o};
            10'h005: prdata = {ctrl_lock_q, 26'h0, dbg_is_err_o, 3'h0, major_rst_en_o};
            10'h006: prdata = {safety_flags_i[15:8], 5'h0, sys_flags_i, 2'h0, has_buserr_i, has_scrub_i, has_nmi_i, has_ecc_i,
                               has_lockstep_i, lockstep_cmp_en_i, safety_flags_i[7:0]};
            10'h008: prdata = {29'h0, ecc_src_q, ecc_ue_q, ecc_ce_q};
            10'h009: prdata = ecc_addr_q;
            10'h00A: prdata = {16'h0, ecc_cnt_q};
            10'h00B: prdata = {23'h0, ecc_ie_q, 6'h0, ecc_inject_o};
            10'h00C: prdata = {16'h0, safety_evt_en_o};
            10'h00D: prdata = {16'h0, safety_inj_o};
            10'h00E: prdata = {16'h0, safety_ie_q};
            10'h00F: prdata = {16'h0, safety_nmi_en_o};
            10'h014: prdata = {20'h0, scrub_exp_o, 7'h0, scrub_en_o};
            10'h015: prdata = {16'h0, scrub_pass_q};
            10'h016: prdata = {27'h0, wdt_cause_i};
            10'h3FF: prdata = 32'h5359_0101;
            default: prdata = 32'h0;
        endcase
    end

    wire clr_v   = wr && widx == 10'h001 && pstrb[0] && pwdata[0];
    wire clr_ovf = wr && widx == 10'h001 && pstrb[0] && pwdata[3];

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            v_q <= 1'b0; ovf_q <= 1'b0; wr_q <= 1'b0; fetch_q <= 1'b0;
            resp_q <= 2'b00; addr_q <= 32'h0; ie_q <= 1'b0; wfi_cg_en_o <= 1'b0;
            major_rst_en_o <= 1'b1; ctrl_lock_q <= 1'b0;
            ecc_ce_q <= 1'b0; ecc_ue_q <= 1'b0; ecc_src_q <= 1'b0; ecc_ie_q <= 1'b0;
            ecc_addr_q <= 32'h0; ecc_cnt_q <= 16'h0; ecc_inject_q <= 2'b00;
            dbg_is_err_o <= 1'b0; safety_evt_en_o <= 16'hFFFF; safety_nmi_en_o <= 16'h0000;
            safety_inj_q <= 16'h0000; safety_ie_q <= 16'h0000;
            scrub_en_o <= 1'b0; scrub_exp_o <= 4'h0; scrub_pass_q <= 16'h0;
        end else begin
            if (wr && widx == 10'h005 && !ctrl_lock_q) begin
                if (pstrb[0]) begin major_rst_en_o <= pwdata[0]; dbg_is_err_o <= pwdata[4]; end
                if (pstrb[3]) ctrl_lock_q    <= pwdata[31];
            end
            if (wr && widx == 10'h00C && !ctrl_lock_q) begin
                if (pstrb[0]) safety_evt_en_o[7:0]  <= pwdata[7:0];
                if (pstrb[1]) safety_evt_en_o[15:8] <= pwdata[15:8];
            end
            if (wr && widx == 10'h00D && !ctrl_lock_q) begin
                if (pstrb[0]) safety_inj_q[7:0]  <= pwdata[7:0];
                if (pstrb[1]) safety_inj_q[15:8] <= pwdata[15:8];
            end
            if (wr && widx == 10'h00E && !ctrl_lock_q) begin
                if (pstrb[0]) safety_ie_q[7:0]  <= pwdata[7:0];
                if (pstrb[1]) safety_ie_q[15:8] <= pwdata[15:8];
            end
            if (wr && widx == 10'h00F && !ctrl_lock_q && has_nmi_i) begin
                if (pstrb[0]) safety_nmi_en_o[7:0]  <= pwdata[7:0];
                if (pstrb[1]) safety_nmi_en_o[15:8] <= pwdata[15:8];
            end
            if (wr && widx == 10'h014 && !ctrl_lock_q && has_scrub_i) begin
                if (pstrb[0]) scrub_en_o  <= pwdata[0];
                if (pstrb[1]) scrub_exp_o <= pwdata[11:8];
            end
            if (scrub_pass_i) scrub_pass_q <= scrub_pass_q + 16'd1;
            if (wr && widx == 10'h008 && pstrb[0]) begin
                if (pwdata[0]) ecc_ce_q <= 1'b0;
                if (pwdata[1]) ecc_ue_q <= 1'b0;
            end
            if (wr && widx == 10'h00A) ecc_cnt_q <= 16'h0;
            if (wr && widx == 10'h00B && has_ecc_i && !ctrl_lock_q) begin
                if (pstrb[0]) ecc_inject_q <= pwdata[1:0];
                if (pstrb[1]) ecc_ie_q     <= pwdata[8];
            end
            if (ecc_ce_i || ecc_ue_i) begin
                ecc_src_q  <= ecc_src_sram_i;
                ecc_addr_q <= ecc_addr_i;
            end
            if (ecc_ce_i) begin
                ecc_ce_q <= 1'b1;
                if (ecc_cnt_q != 16'hFFFF) ecc_cnt_q <= ecc_cnt_q + 16'd1;
            end
            if (ecc_ue_i) ecc_ue_q <= 1'b1;
            if (wr && widx == 10'h003 && pstrb[0]) ie_q <= pwdata[0];
            if (wr && widx == 10'h004 && pstrb[0]) wfi_cg_en_o <= pwdata[0];
            if (clr_ovf) ovf_q <= 1'b0;
            if (berr_i && berr_multi_i) ovf_q <= 1'b1;   // >1 error in one cycle; V-already-set case below honours clr_v
            if (berr_i && (v_q && !clr_v)) begin
                ovf_q <= 1'b1;                     // keep the first error
            end else if (berr_i) begin
                v_q     <= 1'b1;
                addr_q  <= berr_addr_i;
                wr_q    <= berr_write_i;
                fetch_q <= berr_fetch_i;
                resp_q  <= berr_resp_i;
            end else if (clr_v) begin
                v_q <= 1'b0;
            end
        end
    end

    assign irq_o = (v_q && ie_q) || (ecc_ce_q && ecc_ie_q);
endmodule
