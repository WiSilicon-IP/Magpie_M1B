// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// apb_wdt -- APB4 watchdog timer, clean-room design.
//   SAFETY=0 (default, v1.0 behaviour):
//     Two-stage timeout: 1st expiry sets IS.TO (+irq) and reloads; 2nd expiry
//     with IS.TO still set and CTRL.RSTEN=1 pulses wdt_rst_o for RST_CYCLES.
//     FEED key reloads; LOCK key protects LOAD/CTRL. dbg_halt_i pauses.
//     wdt_clk_i, lc_prod_i unused; safety_req_o, wdt_cause_o, wdt_err_o idle.
//   SAFETY=1 (ASIL B safety watchdog, R16 / R19):
//     HSR-WDT-01 window: feed while VALUE > WINDOW is a failure
//     HSR-WDT-02 feed = FEED 0xA5A5A5A5 then FEED 0x5A5A5A5A; anything else fails
//     HSR-WDT-03 EN sticky (reset only), one-time LOCK, AUTO_EN parameter
//     HSR-WDT-04 counts on wdt_clk_i; pclk-stop and wdt_clk-stop both detected
//     HSR-WDT-05 IS.WARN pre-warning at VALUE == WARN; failure -> safety_req_o,
//                (failure state and wdt_rst_o request held in the wdt_por_n domain:
//                 wdt_rst_o clears itself after the system reset is seen, the
//                 failure state stays until FAILCLR)
//                wdt_rst_o (if RSTEN or AUTO_EN), cause on wdt_cause_o
//     HSR-WDT-06 lc_prod_i=1: dbg_halt_i does not pause the counter
//     HSR-WDT-07 CTRL.TEST self-test (flags only, until LOCK); duplicate counter
//     HSR-SYS-08 failure outputs come from wdt_clk-domain flops (and from pclk
//                flops for wdt_clk stop), no path through a stopped clock;
//                wdt_err_o is the independent dual-rail error pin (01 = ok)
//   Register map: regs/apb_wdt.yaml (block generated into apb_wdt_regs.v).
// ---------------------------------------------------------------------------
`default_nettype none
module apb_wdt #(
    parameter integer RST_CYCLES = 16,      // SAFETY=0: width of the wdt_rst_o pulse (1..255)
    parameter integer SAFETY     = 0,       // 1 = safety watchdog
    parameter integer AUTO_EN    = 0        // SAFETY=1: running and resetting out of reset
) (
    input  wire        pclk,
    input  wire        presetn,
    input  wire        pclken,     // APB clock enable (PCLKEN); tie 1 if unused
    // APB4 slave
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    input  wire [3:0]  pstrb,
    input  wire [2:0]  pprot,      // accepted, not checked
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,
    // debug / lifecycle
    input  wire        dbg_halt_i,
    input  wire        lc_prod_i,  // SAFETY=1: 1 = PROD lifecycle (debug cannot pause)
    // independent watchdog clock (SAFETY=1; tie to pclk if no separate oscillator)
    input  wire        wdt_clk_i,
    input  wire        wdt_por_n,  // SAFETY=1: POR-domain reset (not the system reset) for the failure state
    // outputs
    output wire        irq_o,      // active high, level
    output wire        wdt_rst_o,  // reset request (SAFETY=0: pulse; SAFETY=1: flop, held until presetn seen low)
    output wire        safety_req_o,      // SAFETY=1: failure (level until reset)
    output wire [4:0]  wdt_cause_o,       // {cnterr, clkstop, sequence, window, timeout}
    output wire [1:0]  wdt_err_o          // SAFETY=1: dual rail, 2'b01 = ok, 2'b10 = failed
);
    localparam S = (SAFETY != 0);
    localparam [31:0] FEED_KEY   = 32'hFEED_C0DE;
    localparam [31:0] UNLOCK_KEY = 32'hC0DE_5AFE;
    localparam [31:0] KEY1       = 32'hA5A5_A5A5;
    localparam [31:0] KEY2       = 32'h5A5A_5A5A;

    wire [31:0] load, window, warn_v, feed_key;
    wire [23:0] clkmon;
    wire [7:0]  presc;
    wire        rsten, ie, en, test_q;
    wire        feed_wr, lock_wr;
    wire [30:0] lock_key_hi;
    wire        is_to, is_bad, is_warn, is_win, is_seq, is_clk, is_cnt;
    wire [31:0] value;
    wire        locked;
    wire        en_hwe;
    wire        to_set, bad_set, warn_set, win_set, seq_set, clk_set, cnt_set;
    wire        st_fail, st_test, st_busy, st_run;
    wire [4:0]  cause_rd;
    wire        failclr;

    apb_wdt_regs u_regs (
        .pclk(pclk), .presetn(presetn), .pclken(pclken),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .pstrb(pstrb), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .wprot_i(locked),
        .load_val_q(load),
        .value_val_i(value),
        .ctrl_presc_q(presc), .ctrl_test_q(test_q), .ctrl_rsten_q(rsten), .ctrl_ie_q(ie),
        .ctrl_en_q(en), .ctrl_en_hwe(en_hwe), .ctrl_en_hwd(1'b1),
        .feed_wr(feed_wr), .feed_key_pulse(feed_key),
        .is_cnterr_q(is_cnt), .is_cnterr_set(cnt_set),
        .is_clkerr_q(is_clk), .is_clkerr_set(clk_set),
        .is_seqerr_q(is_seq), .is_seqerr_set(seq_set),
        .is_winerr_q(is_win), .is_winerr_set(win_set),
        .is_warn_q(is_warn),  .is_warn_set(warn_set),
        .is_badfeed_q(is_bad), .is_badfeed_set(bad_set),
        .is_to_q(is_to), .is_to_set(to_set),
        .lock_wr(lock_wr), .lock_key_pulse(lock_key_hi), .lock_locked_i(locked),
        .window_val_q(window), .warn_val_q(warn_v), .clkmon_cyc_q(clkmon),
        .sft_stat_cause_i(cause_rd), .failclr_wr(), .failclr_clr_pulse(failclr),
        .sft_stat_fail_i(st_fail), .sft_stat_test_i(st_test), .sft_stat_cfgbusy_i(st_busy),
        .sft_stat_run_i(st_run), .sft_stat_locked_i(locked), .sft_stat_safety_i(S[0])
    );

    generate if (!S) begin : g_v10
        // ================================================ v1.0 watchdog
        reg         locked_q;
        reg  [7:0]  pcnt;
        reg  [7:0]  rst_cnt;
        reg  [31:0] value_q;
        wire feed_ok  = feed_wr &  (feed_key == FEED_KEY);
        wire feed_bad = feed_wr & ~(feed_key == FEED_KEY);
        wire tick     = en & ~dbg_halt_i & (pcnt == presc);
        wire at0      = (value_q == 32'h0);
        wire expire   = tick & at0;
        wire rst_fire = expire &  is_to & rsten;

        // lock: exact key (all four byte lanes) unlocks, any other write locks
        wire unlock = lock_wr && (pstrb == 4'hF) && ({lock_key_hi, pwdata[0]} == UNLOCK_KEY);
        always @(posedge pclk or negedge presetn)
            if (!presetn)     locked_q <= 1'b0;
            else if (lock_wr) locked_q <= ~unlock;

        always @(posedge pclk or negedge presetn)
            if (!presetn)                           pcnt <= 8'h0;
            else if (!en || feed_ok)                pcnt <= 8'h0;
            else if (!dbg_halt_i)                   pcnt <= (pcnt == presc) ? 8'h0 : pcnt + 8'h1;

        // While disabled VALUE follows LOAD, so counting starts from LOAD on the
        // first enabled cycle: first timeout = (LOAD+1)*(PRESC+1) PCLK after the
        // CTRL.EN write (same as every later period and every FEED).
        always @(posedge pclk or negedge presetn)
            if (!presetn)                 value_q <= 32'hFFFF_FFFF;   // = LOAD reset value
            else if (!en || feed_ok)      value_q <= load;
            else if (tick)                value_q <= at0 ? load : value_q - 32'h1;

        always @(posedge pclk or negedge presetn)
            if (!presetn)            rst_cnt <= 8'h0;
            else if (rst_fire)       rst_cnt <= RST_CYCLES[7:0];
            else if (rst_cnt != 0)   rst_cnt <= rst_cnt - 8'h1;

        assign locked   = locked_q;
        assign value    = value_q;
        assign en_hwe   = 1'b0;
        assign to_set   = expire & ~is_to;
        assign bad_set  = feed_bad;
        assign {warn_set, win_set, seq_set, clk_set, cnt_set} = 5'b0;
        assign {st_fail, st_test, st_busy, st_run} = 4'b0;
        assign cause_rd = 5'b0;
        assign wdt_rst_o    = (rst_cnt != 8'h0);
        assign irq_o        = is_to & ie;
        assign safety_req_o = 1'b0;
        assign wdt_cause_o  = 5'b0;
        assign wdt_err_o    = 2'b01;
    end else begin : g_safe
        // ================================================ safety watchdog, pclk side
        reg  locked_q, en_stk, key1, seq_fail, wstop_fail, feed_tog;
        wire test   = test_q & ~locked_q;
        wire en_eff    = en | (AUTO_EN != 0);
        wire rsten_eff = rsten | (AUTO_EN != 0);

        // HSR-WDT-03: one-time lock (no unlock in SAFETY mode)
        always @(posedge pclk or negedge presetn)
            if (!presetn)     locked_q <= 1'b0;
            else if (lock_wr) locked_q <= 1'b1;
        // HSR-WDT-03: once enabled outside self-test, EN is forced back to 1
        always @(posedge pclk or negedge presetn)
            if (!presetn)              en_stk <= 1'b0;
            else if (en_eff && !test)  en_stk <= 1'b1;
        assign en_hwe = en_stk & ~en;

        // HSR-WDT-02: two-key feed sequence
        wire k1 = (feed_key == KEY1);
        wire k2 = (feed_key == KEY2);
        wire feed_seq_err = feed_wr & en_eff & (key1 ? ~k2 : ~k1);
        wire feed_good    = feed_wr & en_eff & key1 & k2;
        always @(posedge pclk or negedge presetn)
            if (!presetn) begin key1 <= 1'b0; feed_tog <= 1'b0; end
            else if (feed_wr && en_eff) begin
                key1 <= ~key1 & k1;
                if (feed_good) feed_tog <= ~feed_tog;
            end

        // configuration hand-off to the wdt_clk domain (req/ack toggles)
        wire [106:0] live = {load, window, warn_v, presc, en_eff, test, rsten_eff};
        reg  [106:0] snap;
        reg          req;
        reg  [1:0]   ack_s;
        wire         ack_w;
        wire         busy  = (req != ack_s[1]);
        wire         dirty = (live != snap);
        always @(posedge pclk or negedge presetn)
            if (!presetn) begin
                snap  <= {32'hFFFF_FFFF, 32'hFFFF_FFFF, 32'h0, 8'h0, (AUTO_EN != 0), 1'b0, (AUTO_EN != 0)};
                req   <= 1'b0;
                ack_s <= 2'b0;
            end else begin
                ack_s <= {ack_s[0], ack_w};
                if (dirty && !busy) begin snap <= live; req <= ~req; end
            end

        // ping-pong clock monitor + status transfer
        reg         ping;
        reg  [1:0]  pong_s;
        reg  [23:0] wmon;
        wire        pong_w;
        wire [31:0] st_value_w;
        wire [4:0]  st_evt_w;
        wire        st_run_w;
        reg  [31:0] value_q;
        reg  [4:0]  evt_seen;
        reg         run_q;
        wire        pong_edge = (pong_s[1] == ping);   // echo of the current ping arrived
        always @(posedge pclk or negedge presetn)
            if (!presetn) begin
                ping <= 1'b0; pong_s <= 2'b0; wmon <= 24'h0;
                value_q <= 32'hFFFF_FFFF; evt_seen <= 5'h0; run_q <= 1'b0;
            end else begin
                pong_s <= {pong_s[0], pong_w};
                if (pong_edge) begin
                    ping     <= ~ping;
                    wmon     <= 24'h0;
                    value_q  <= st_value_w;            // stable since before the pong edge
                    evt_seen <= st_evt_w;
                    run_q    <= st_run_w;
                end else if (wmon != 24'hFFFFFF) wmon <= wmon + 24'h1;
            end
        wire [4:0] evt_new = pong_edge ? (st_evt_w ^ evt_seen) : 5'h0;   // {cnt, clk, win, warn, to}
        wire       wstop   = en_stk & (wmon >= clkmon);                   // wdt_clk stopped

        // R19 contract: failure state and reset request live in the POR domain
        // (wdt_por_n), so the system reset they cause cannot clear them. The
        // reset request is a flop that clears itself once presetn (system reset)
        // has been seen low; the failure state stays until FAILCLR (re-arm).
        reg       rst_req_p, clr_tog;
        reg [1:0] porp;                                   // wdt_por_n: async assert, sync release
        always @(posedge pclk or negedge wdt_por_n)
            if (!wdt_por_n) porp <= 2'b00; else porp <= {porp[0], 1'b1};
        wire      por_p_n = porp[1];
        reg [1:0] seen_p;
        always @(posedge pclk or negedge por_p_n)
            if (!por_p_n) begin
                seq_fail <= 1'b0; wstop_fail <= 1'b0; rst_req_p <= 1'b0; clr_tog <= 1'b0; seen_p <= 2'b0;
            end else begin
                seen_p <= {seen_p[0], presetn};
                if (failclr) begin
                    seq_fail <= 1'b0; wstop_fail <= 1'b0; clr_tog <= ~clr_tog;
                end else if (!test) begin
                    if (feed_seq_err) seq_fail   <= 1'b1;
                    if (wstop)        wstop_fail <= 1'b1;
                end
                if (!seen_p[1])                                        rst_req_p <= 1'b0;
                else if (!test && (feed_seq_err || wstop) && rsten_eff) rst_req_p <= 1'b1;
            end

        // wdt_clk domain
        wire [4:0] fail_w;
        wire       rst_req_w;
        apb_wdt_wdom #(.AUTO_EN(AUTO_EN)) u_wdom (
            .wclk(wdt_clk_i), .rst_ni(presetn), .por_ni(wdt_por_n),
            .cfg_req(req), .cfg_ack(ack_w),
            .cfg_load(snap[106:75]), .cfg_window(snap[74:43]), .cfg_warn(snap[42:11]),
            .cfg_presc(snap[10:3]), .cfg_en(snap[2]), .cfg_test(snap[1]), .cfg_rsten(snap[0]),
            .clr_tog(clr_tog), .rst_req(rst_req_w),
            .feed_tog(feed_tog), .ping(ping), .pong(pong_w),
            .dbg_halt_i(dbg_halt_i), .lc_prod_i(lc_prod_i),
            .st_value(st_value_w), .st_evt(st_evt_w), .st_run(st_run_w),
            .fail_cause(fail_w)
        );

        // outputs: OR of the two domains' sticky failure flops (monotonic)
        wire [4:0] cause = fail_w | {1'b0, wstop_fail, seq_fail, 2'b00};
        wire       fail  = |cause;
        assign wdt_cause_o  = cause;
        assign safety_req_o = fail;
        assign wdt_rst_o    = rst_req_w | rst_req_p;      // flop outputs only (glitch-free)
        assign wdt_err_o    = {fail, ~fail};

        assign locked   = locked_q;
        assign value    = value_q;
        assign to_set   = evt_new[0];
        assign warn_set = evt_new[1];
        assign win_set  = evt_new[2];
        assign clk_set  = evt_new[3] | (wstop & test);
        assign cnt_set  = evt_new[4];
        assign seq_set  = feed_seq_err;
        assign bad_set  = feed_seq_err;
        // APB read path: wdt_clk-domain failure flags through a 2-flop synchroniser
        reg [4:0] failw_s0, failw_s1;
        always @(posedge pclk or negedge presetn)
            if (!presetn) begin failw_s0 <= 5'h0; failw_s1 <= 5'h0; end
            else begin failw_s0 <= fail_w; failw_s1 <= failw_s0; end
        assign cause_rd = failw_s1 | {1'b0, wstop_fail, seq_fail, 2'b00};
        assign st_fail  = |cause_rd;
        assign st_test  = test;
        assign st_busy  = busy | dirty;
        assign st_run   = run_q;
        assign irq_o    = ie & (is_warn | is_to | is_win | is_seq | is_clk | is_cnt);
    end endgenerate
endmodule
`default_nettype wire
