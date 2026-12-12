// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// soc_rstgen.v -- system reset generator with reset-cause capture
// -----------------------------------------------------------------------------
// * por_n   : external power-on / pin reset (async assert, sync release)
// * wdt_req : watchdog reset request (pulse from apb_wdt.wdt_rst_o)
// * dbg_req : debug-module ndmreset (level while the debugger holds it)
// * safety_req : safety error reset request (lockstep mismatch / uncorrectable ECC)
// POR asserts reset asynchronously. A watchdog or debug request is sampled on
// a rising clock edge and asserts sys_rst_n then; keep each request high through
// an edge. Reset stays low for HOLD cycles after the last sampled request,
// then releases synchronously. The WDT itself is
// reset by sys_rst_n, so its request pulse ends early; the stretcher makes the
// system reset length independent of that.
// rst_cause is reset only by por_n, so firmware can read why it rebooted:
//   bit0 POR/pin, bit1 watchdog, bit2 debugger (ndmreset), bit3 safety error.
//   Write-1-to-clear via cause_clr (SoC control register).
// safety_flags (POR domain, sticky, W1C through safety_clr): one bit per safety_evt
//   source, 16 bits (bit0 lockstep mismatch, bit1 uncorrectable memory error, bit4
//   watchdog safety request, bit7 system integrity, ...; the authoritative table is
//   docs/html/integration/soc_resource_map.html). They drive the dual-rail
//   safety_err_o pins and survive the system reset they cause.
// sys_flags (same domain, W1C): what was seen behind bit7 — bit0 debug activity
//   (set even when debug is not configured as an error), bit1 test mode, bit2
//   external safety request (HSR-SYS-04/05, HSR-DBG-03).
//
// WDT_ASYNC = 1 (HSR-SYS-08, R19): watchdog path that works with the main clock
// stopped. The three wdt_*_a_i inputs come from the watchdog's own clock domain
// (glitch-free, i.e. flop outputs) and act asynchronously:
//   wdt_arst_req_a_i   sets the reset-hold flop -> sys_rst_n falls without a clk edge;
//                      release is synchronous, HOLD clk cycles after the request
//                      is gone. rst_cause bit1 is set.
//   wdt_safety_req_a_i sets safety flag bit4 and the safety_err_o rails.
//   wdt_err_a_i        drives the safety_err_o rails directly while it is high.
// The watchdog must hold these requests from flops that sys_rst_n does NOT clear
// (POR-reset or self-clearing after it has seen the reset), otherwise the request
// would remove itself. With WDT_ASYNC = 0 (default) the three inputs are ignored
// and the logic is the synchronous one above.
// =============================================================================
module soc_rstgen #(
    parameter integer HOLD = 16,
    parameter         WDT_ASYNC = 0
) (
    input  wire        clk,
    input  wire        por_n,
    input  wire        wdt_req,
    input  wire        dbg_req,
    input  wire        safety_req,    // one or more cycles; sampled like wdt_req
    input  wire [15:0] safety_evt,    // event pulses/levels, bit assignment: soc_resource_map
    input  wire [2:0]  sys_evt,       // detail of safety_evt[7]: {external request, test mode, debug}
    input  wire [3:0]  cause_clr,
    input  wire [15:0] safety_clr,
    input  wire [2:0]  sys_clr,
    // used only when WDT_ASYNC = 1 (otherwise ignored, may be left open)
    input  wire        wdt_arst_req_a_i,
    input  wire        wdt_safety_req_a_i,
    input  wire        wdt_err_a_i,
    output wire        sys_rst_n,
    output wire        por_rst_n_o,   // POR-only reset (debug module domain)
    output wire [3:0]  rst_cause,
    output wire [15:0] safety_flags,
    output reg  [2:0]  sys_flags,
    output wire [1:0]  safety_err_o   // dual rail: 2'b01 = no error
);
    localparam integer CW = $clog2(HOLD + 1);

    // synchronised POR
    reg [1:0] por_sync;
    always @(posedge clk or negedge por_n) begin
        if (!por_n) por_sync <= 2'b00;
        else        por_sync <= {por_sync[0], 1'b1};
    end
    wire por_rst_n = por_sync[1];
    assign por_rst_n_o = por_rst_n;

    wire a_rst = (WDT_ASYNC != 0) ? wdt_arst_req_a_i   : 1'b0;
    wire a_req = (WDT_ASYNC != 0) ? wdt_safety_req_a_i : 1'b0;
    wire a_err = (WDT_ASYNC != 0) ? wdt_err_a_i        : 1'b0;

    reg [CW-1:0] hold_cnt;
    reg          rst_q;          // 1 = system held in reset
    wire         wdt_a_rst_seen, wdt_a_req_seen;
    wire         req = wdt_req | dbg_req | safety_req;

    generate if (WDT_ASYNC != 0) begin : g_wdt_async
        // Same stretcher, plus an asynchronous set from the watchdog domain.
        always @(posedge clk or negedge por_rst_n or posedge a_rst) begin
            if (!por_rst_n) begin
                hold_cnt <= HOLD[CW-1:0];
                rst_q    <= 1'b1;
            end else if (a_rst) begin
                hold_cnt <= HOLD[CW-1:0];
                rst_q    <= 1'b1;
            end else if (req) begin
                hold_cnt <= HOLD[CW-1:0];
                rst_q    <= 1'b1;
            end else if (hold_cnt != {CW{1'b0}}) begin
                hold_cnt <= hold_cnt - 1'b1;
            end else begin
                rst_q    <= 1'b0;
            end
        end
        reg rst_seen_q, req_seen_q;
        always @(posedge clk or negedge por_rst_n or posedge a_rst) begin
            if (!por_rst_n)        rst_seen_q <= 1'b0;
            else if (a_rst)        rst_seen_q <= 1'b1;
            else if (cause_clr[1]) rst_seen_q <= 1'b0;
        end
        always @(posedge clk or negedge por_rst_n or posedge a_req) begin
            if (!por_rst_n)          req_seen_q <= 1'b0;
            else if (a_req)          req_seen_q <= 1'b1;
            else if (safety_clr[4])  req_seen_q <= 1'b0;
        end
        assign wdt_a_rst_seen = rst_seen_q;
        assign wdt_a_req_seen = req_seen_q;
    end else begin : g_wdt_sync
        assign wdt_a_rst_seen = 1'b0;
        assign wdt_a_req_seen = 1'b0;
        always @(posedge clk or negedge por_rst_n) begin
            if (!por_rst_n) begin
                hold_cnt <= HOLD[CW-1:0];
                rst_q    <= 1'b1;
            end else if (req) begin
                hold_cnt <= HOLD[CW-1:0];
                rst_q    <= 1'b1;
            end else if (hold_cnt != {CW{1'b0}}) begin
                hold_cnt <= hold_cnt - 1'b1;
            end else begin
                rst_q    <= 1'b0;
            end
        end
    end endgenerate

    // Registered only: wdt_req comes from a block that sys_rst_n itself resets, so a
    // combinational path from req to sys_rst_n would form an async-reset loop.
    assign sys_rst_n = por_rst_n & ~rst_q;

    reg [3:0] rst_cause_q;
    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) begin
            rst_cause_q <= 4'b0001;
        end else begin
            rst_cause_q <= (rst_cause_q & ~cause_clr) | {safety_req, dbg_req, wdt_req, 1'b0};
        end
    end
    assign rst_cause = rst_cause_q | {2'b00, wdt_a_rst_seen, 1'b0};

    // Sticky safety flags and the dual-rail error pins (two separate flops).
    reg        err_p, ok_n;
    reg [15:0] safety_flags_q;
    wire [15:0] flags_nxt = (safety_flags_q & ~safety_clr) | safety_evt;
    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) begin
            safety_flags_q <= 16'h0000;
            sys_flags      <= 3'b000;
            err_p          <= 1'b0;
            ok_n           <= 1'b1;
        end else begin
            safety_flags_q <= flags_nxt;
            sys_flags      <= (sys_flags & ~sys_clr) | sys_evt;
            err_p          <= |flags_nxt;
            ok_n           <= ~|flags_nxt;
        end
    end
    assign safety_flags = safety_flags_q | {11'b0, wdt_a_req_seen, 4'b0};
    wire   a_bad        = a_err | wdt_a_req_seen;          // asynchronous: no clk needed
    assign safety_err_o = {err_p | a_bad, ok_n & ~a_bad};
endmodule
