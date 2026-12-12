// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// apb_wdt_wdom -- wdt_clk domain of the safety watchdog (apb_wdt SAFETY=1).
//   * counter + duplicate counter (HSR-WDT-07), window check (HSR-WDT-01),
//     pre-warning (HSR-WDT-05), PROD debug rule (HSR-WDT-06)
//   * pclk-stop detection through the ping-pong toggle (HSR-WDT-04)
//   * failures are sticky flops in this domain, so the reset request and
//     the error pin work with pclk stopped (HSR-SYS-08 / R19)
// CDC (all from the pclk domain, each through 2 flops here):
//   cfg_req  toggle; cfg_* bus is held stable by the pclk side while the
//            request is outstanding (captured only on a synchronised edge)
//   feed_tog toggle per accepted two-key feed
//   ping     toggle; echoed back as pong. The status bus st_* is updated in
//            the same cycle the pong toggles and is stable until the next one.
//   dbg_halt_i, lc_prod_i quasi-static levels
// ---------------------------------------------------------------------------
`default_nettype none
module apb_wdt_wdom #(
    parameter integer AUTO_EN  = 0,
    parameter integer PSTOP_TO = 64      // wdt_clk cycles without a ping edge -> pclk stopped
) (
    input  wire        wclk,
    input  wire        rst_ni,           // async assert (presetn), released synchronously here
    input  wire        por_ni,           // POR-domain reset: failure state and reset request (R19)
    // configuration (pclk domain, stable while cfg_req differs from cfg_ack)
    input  wire        cfg_req,
    output reg         cfg_ack,
    input  wire [31:0] cfg_load,
    input  wire [31:0] cfg_window,
    input  wire [31:0] cfg_warn,
    input  wire [7:0]  cfg_presc,
    input  wire        cfg_en,
    input  wire        cfg_test,
    input  wire        cfg_rsten,        // failure also requests a system reset
    input  wire        clr_tog,          // FAILCLR toggle from the pclk domain (POR-domain flop)
    input  wire        feed_tog,
    input  wire        ping,
    output reg         pong,
    input  wire        dbg_halt_i,
    input  wire        lc_prod_i,
    // status snapshot (stable while pong is unchanged)
    output reg  [31:0] st_value,
    output reg  [4:0]  st_evt,           // event toggles {cnt, clk, win, warn, to}
    output reg         st_run,
    // failure (wdt_clk domain flops)
    output reg  [4:0]  fail_cause,       // {cnterr, clkstop, seq(unused=0), window, timeout}; POR domain
    output reg         rst_req           // POR-domain flop: set on a failure (if rsten), cleared once the
                                         // system reset (rst_ni low) has been seen
);
    // ---------------------------------------------------------------- reset
    reg [1:0] rs;
    always @(posedge wclk or negedge rst_ni)
        if (!rst_ni) rs <= 2'b00; else rs <= {rs[0], 1'b1};
    wire rst_n = rs[1];

    // ---------------------------------------------------------------- sync
    reg [2:0] req_s, feed_s, ping_s;
    reg [1:0] halt_s, prod_s;
    always @(posedge wclk or negedge rst_n)
        if (!rst_n) begin
            req_s <= 3'b0; feed_s <= 3'b0; ping_s <= 3'b0; halt_s <= 2'b0; prod_s <= 2'b0;
        end else begin
            req_s  <= {req_s[1:0],  cfg_req};
            feed_s <= {feed_s[1:0], feed_tog};
            ping_s <= {ping_s[1:0], ping};
            halt_s <= {halt_s[0], dbg_halt_i};
            prod_s <= {prod_s[0], lc_prod_i};
        end
    wire req_edge  = req_s[2]  ^ req_s[1];
    wire feed_ev   = feed_s[2] ^ feed_s[1];
    wire ping_edge = ping_s[2] ^ ping_s[1];

    // ---------------------------------------------------------------- config
    reg [31:0] load, window, warn;
    reg [7:0]  presc;
    reg        en, test, rsten;
    always @(posedge wclk or negedge rst_n)
        if (!rst_n) begin
            load <= 32'hFFFF_FFFF; window <= 32'hFFFF_FFFF; warn <= 32'h0;
            presc <= 8'h0; en <= (AUTO_EN != 0); test <= 1'b0; rsten <= (AUTO_EN != 0); cfg_ack <= 1'b0;
        end else if (req_edge) begin
            load <= cfg_load; window <= cfg_window; warn <= cfg_warn;
            presc <= cfg_presc; en <= cfg_en; test <= cfg_test; rsten <= cfg_rsten;
            cfg_ack <= req_s[1];
        end

    // ---------------------------------------------------------------- counter
    wire       pause  = halt_s[1] & ~prod_s[1];          // HSR-WDT-06
    reg  [7:0] pcnt;
    reg [31:0] value, value_b;                           // value_b: duplicate (HSR-WDT-07)
    wire       failed = |fail_cause;
    wire       run    = en & ~failed;
    wire       tick   = run & ~pause & (pcnt == presc);
    wire       at0    = (value == 32'h0);
    wire       ev_to  = tick & at0;
    wire       ev_win = run & feed_ev & (value > window);
    wire       ok_fd  = run & feed_ev & ~(value > window);
    wire       ev_wrn = tick & (warn != 32'h0) & (value == warn + 32'h1);
    wire       ev_cnt = run & (value != value_b);

    reg [6:0]  pstop_cnt;
    wire       ev_clk = run & (pstop_cnt == PSTOP_TO[6:0]);

    always @(posedge wclk or negedge rst_n)
        if (!rst_n)                    pcnt <= 8'h0;
        else if (!run || ok_fd)        pcnt <= 8'h0;
        else if (!pause)               pcnt <= (pcnt == presc) ? 8'h0 : pcnt + 8'h1;

    // in self-test a failure only produces an event; the counter restarts
    wire restart = !run || ok_fd || (test && (ev_to || ev_win || ev_cnt || ev_clk));
    always @(posedge wclk or negedge rst_n)
        if (!rst_n) begin
            value <= 32'hFFFF_FFFF; value_b <= 32'hFFFF_FFFF;
        end else if (restart) begin
            value <= load; value_b <= load;
        end else if (tick && !at0) begin
            value <= value - 32'h1; value_b <= value_b - 32'h1;
        end

    // pclk-stop detector: ping must toggle within PSTOP_TO wdt_clk cycles
    always @(posedge wclk or negedge rst_n)
        if (!rst_n)                       pstop_cnt <= 7'h0;
        else if (ping_edge || !run)       pstop_cnt <= 7'h0;
        else if (pstop_cnt != PSTOP_TO[6:0]) pstop_cnt <= pstop_cnt + 7'h1;

    // ---------------------------------------------------------------- failure (POR domain)
    // R19 contract: the failure state and the reset request survive the system
    // reset they cause (por_ni only). The reset request clears itself once the
    // system reset has been seen; the failure state stays until software writes
    // FAILCLR (re-arm).
    reg [1:0] porw;                                       // por_ni: async assert, sync release
    always @(posedge wclk or negedge por_ni)
        if (!por_ni) porw <= 2'b00; else porw <= {porw[0], 1'b1};
    wire por_n = porw[1];
    reg [2:0] clr_s;
    reg [1:0] seen_s;
    always @(posedge wclk or negedge por_n)
        if (!por_n) begin clr_s <= 3'b0; seen_s <= 2'b0; end
        else begin clr_s <= {clr_s[1:0], clr_tog}; seen_s <= {seen_s[0], rst_ni}; end
    wire clr_ev   = clr_s[2] ^ clr_s[1];
    wire [4:0] ev = (!test && run) ? {ev_cnt, ev_clk, 1'b0, ev_win, ev_to} : 5'h0;
    always @(posedge wclk or negedge por_n)
        if (!por_n)      fail_cause <= 5'h0;
        else if (clr_ev) fail_cause <= 5'h0;
        else             fail_cause <= fail_cause | ev;
    always @(posedge wclk or negedge por_n)
        if (!por_n)                   rst_req <= 1'b0;
        else if (!seen_s[1])          rst_req <= 1'b0;          // system reset observed
        else if ((|ev) && rsten)      rst_req <= 1'b1;

    // ---------------------------------------------------------------- status
    reg [4:0] evt_t;
    always @(posedge wclk or negedge rst_n)
        if (!rst_n) evt_t <= 5'h0;
        else        evt_t <= evt_t ^ {ev_cnt, ev_clk, ev_win, ev_wrn, ev_to};

    always @(posedge wclk or negedge rst_n)
        if (!rst_n) begin
            pong <= 1'b0; st_value <= 32'hFFFF_FFFF; st_evt <= 5'h0; st_run <= 1'b0;
        end else if (ping_edge) begin
            pong     <= ping_s[1];
            st_value <= value;
            st_evt   <= evt_t;
            st_run   <= run;
        end
endmodule
`default_nettype wire
