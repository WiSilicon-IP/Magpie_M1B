// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// soc_plic.v -- PLIC with level-sensitive gateways (Magpie_M1B baseline SoC)
// -----------------------------------------------------------------------------
// Replaces the M1A reference plic.v, whose rising-edge detector loses a level
// interrupt that stays high across claim/complete (seen in SoC test plic_level).
// Single hart, single M-mode context, riscv-plic-spec v1.0.0 subset.
//
// Gateway (per source, level-sensitive, spec 1.0 sec. "Interrupt Gateways"):
//   * request forwarded (pending <= 1) while src is high, not pending and the
//     source is not in service;
//   * claim     : pending <= 0, in_service <= 1;
//   * complete  : in_service <= 0; if src is still high it pends again on the
//     next cycle -- no interrupt is lost.
//   A short pulse that arrives while the source is in service is not captured
//   (level semantics); peripherals in this SoC all drive level irq_o.
//
// MMIO (offset in the 64 MB PLIC window; standard layout, bit i = source i):
//   0x00_0000 + 4*i   priority[i], i = 1..NSRC (3 bits; 0 = never)
//   0x00_1000         pending  (RO)   bits [NSRC:1]
//   0x00_2000         enable   (ctx0) bits [NSRC:1]
//   0x20_0000         threshold (ctx0, 3 bits)
//   0x20_0004         claim (R) / complete (W)
// NOTE: the M1A plic.v used bit (i-1) for source i in pending/enable; v2 uses
// the standard bit i. Firmware written for M1A must be updated.
// Register bus: en+|wstrb| write, en+!|wstrb| read (combinational rdata);
// reg_en is one cycle per access (axi4_to_reg), so claim happens once.
// =============================================================================
module soc_plic #(
    parameter integer NSRC = 15            // sources 1..NSRC (<= 31)
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire [NSRC:1]   src,            // level interrupt requests
    input  wire            en,
    input  wire [31:0]     addr,
    input  wire [31:0]     wdata,
    input  wire [3:0]      wstrb,
    output reg  [31:0]     rdata,
    output wire            meip_o
);
    localparam integer IDW = $clog2(NSRC + 1);

    reg [2:0]    prio_q [1:NSRC];
    reg [NSRC:1] pending_q, inserv_q, enable_q;
    reg [2:0]    thr_q;

    // highest priority enabled pending source, lowest ID on tie
    reg [IDW-1:0] best_id;
    reg [2:0]     best_prio;
    integer i;
    always @(*) begin
        best_id   = {IDW{1'b0}};
        best_prio = 3'd0;
        for (i = 1; i <= NSRC; i = i + 1) begin
            if (pending_q[i] && enable_q[i] && (prio_q[i] > best_prio)) begin
                best_id   = i[IDW-1:0];
                best_prio = prio_q[i];
            end
        end
    end
    assign meip_o = (best_prio > thr_q);

    wire [25:0] off      = addr[25:0];
    wire        is_wr    = en && (wstrb != 4'b0000);
    wire        is_rd    = en && (wstrb == 4'b0000);
    wire        is_prio  = (off[25:12] == 14'h0000) && (off[11:2] >= 10'd1) && (off[11:2] <= NSRC);
    wire        is_pend  = (off == 26'h00_1000);
    wire        is_en    = (off == 26'h00_2000);
    wire        is_thr   = (off == 26'h20_0000);
    wire        is_claim = (off == 26'h20_0004);
    wire [9:0]  pidx     = off[11:2];

    always @(*) begin
        rdata = 32'h0;
        if (is_rd) begin
            if      (is_prio)  rdata = {29'h0, prio_q[pidx]};
            else if (is_pend)  rdata = {{(31-NSRC){1'b0}}, pending_q, 1'b0};
            else if (is_en)    rdata = {{(31-NSRC){1'b0}}, enable_q, 1'b0};
            else if (is_thr)   rdata = {29'h0, thr_q};
            else if (is_claim) rdata = {{(32-IDW){1'b0}}, best_id};
        end
    end

    wire [NSRC:1] claim_mask, complete_mask;
    genvar g;
    generate for (g = 1; g <= NSRC; g = g + 1) begin : g_mask
        assign claim_mask[g]    = is_rd && is_claim && (best_id == g);
        assign complete_mask[g] = is_wr && is_claim && wstrb[0] && enable_q[g] && (wdata[IDW-1:0] == g)
                                  && (wdata[31:IDW] == {(32-IDW){1'b0}});
    end endgenerate

    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (k = 1; k <= NSRC; k = k + 1) prio_q[k] <= 3'd0;
            pending_q <= {NSRC{1'b0}};
            inserv_q  <= {NSRC{1'b0}};
            enable_q  <= {NSRC{1'b0}};
            thr_q     <= 3'd0;
        end else begin
            // gateway: forward level request when idle; claim clears pending
            pending_q <= (pending_q | (src & ~inserv_q)) & ~claim_mask;
            inserv_q  <= (inserv_q | claim_mask) & ~complete_mask;
            if (is_wr && wstrb[0]) begin
                if (is_prio) prio_q[pidx] <= wdata[2:0];
                if (is_thr)  thr_q        <= wdata[2:0];
            end
            if (is_wr && is_en) begin
                for (k = 1; k <= NSRC; k = k + 1)
                    if (wstrb[k/8]) enable_q[k] <= wdata[k];
            end
        end
    end
endmodule
