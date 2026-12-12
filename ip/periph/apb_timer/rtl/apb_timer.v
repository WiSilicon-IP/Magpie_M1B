// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// apb_timer -- dual 32-bit down-counter, APB4, clean-room design.
//   Per channel: 8-bit prescaler, periodic / one-shot / free-running modes,
//   expiry interrupt. dbg_halt_i freezes both channels.
//   Register map: regs/apb_timer.yaml (block generated into apb_timer_regs.v).
//
//   Safety extension (SAFETY=1, ASIL B; default 0 = v1.0 behaviour):
//     HSR-TMR-01 (R7) one-time SFT_LOCK of CH_LOAD/CH_CTRL/SFT_CTRL and
//                     per-register parity; parity error -> PERR + safety_req_o
//     HSR-TMR-02 (R8) SFT_CTRL.DUAL: channel 1 runs on channel 0's settings;
//                     from the next CH_LOAD0 write both counters and expiry
//                     events are compared every cycle; mismatch -> CMPERR +
//                     safety_req_o
// ---------------------------------------------------------------------------
`default_nettype none
module apb_timer #(
    parameter integer SAFETY = 0         // 1 = R7/R8 safety mechanisms present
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
    // debug
    input  wire        dbg_halt_i, // 1 = freeze counters (CPU halted in debug)
    // interrupt (active high, level)
    output wire        irq_o,
    // safety (SAFETY=1; 0 otherwise)
    output wire        safety_req_o // 1 = parity error or dual-channel mismatch (sticky)
);
    localparam S = (SAFETY != 0);

    wire [1:0]  load_wr, ctrl_wr;
    wire [31:0] load_q   [0:1];
    wire [31:0] value    [0:1];
    wire [7:0]  presc    [0:1];
    wire [1:0]  ie, en, is_q, exp_ev, en_hwe;
    wire [1:0]  mode     [0:1];
    wire        dual_q, lock_q, sft_ctrl_wr, sft_lock_wr;
    wire        perr, cmperr, armed, locked;

    apb_timer_regs u_regs (
        .pclk(pclk), .presetn(presetn), .pclken(pclken),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .pstrb(pstrb), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .wprot_i(locked),
        .ch_load0_wr(load_wr[0]), .ch_load0_val_q(load_q[0]),
        .ch_load1_wr(load_wr[1]), .ch_load1_val_q(load_q[1]),
        .ch_value0_val_i(value[0]), .ch_value1_val_i(value[1]),
        .ch_ctrl0_wr(ctrl_wr[0]),
        .ch_ctrl0_presc_q(presc[0]), .ch_ctrl0_ie_q(ie[0]), .ch_ctrl0_mode_q(mode[0]),
        .ch_ctrl0_en_q(en[0]), .ch_ctrl0_en_hwe(en_hwe[0]), .ch_ctrl0_en_hwd(1'b0),
        .ch_ctrl1_wr(ctrl_wr[1]),
        .ch_ctrl1_presc_q(presc[1]), .ch_ctrl1_ie_q(ie[1]), .ch_ctrl1_mode_q(mode[1]),
        .ch_ctrl1_en_q(en[1]), .ch_ctrl1_en_hwe(en_hwe[1]), .ch_ctrl1_en_hwd(1'b0),
        .ch_is0_exp_q(is_q[0]), .ch_is0_exp_set(exp_ev[0]),
        .ch_is1_exp_q(is_q[1]), .ch_is1_exp_set(exp_ev[1]),
        .sft_ctrl_wr(sft_ctrl_wr), .sft_ctrl_dual_q(dual_q),
        .sft_lock_wr(sft_lock_wr), .sft_lock_lock_q(lock_q), .sft_lock_lock_clr(1'b0),
        .sft_stat_cmperr_i(cmperr), .sft_stat_armed_i(armed), .sft_stat_perr_i(perr),
        .sft_stat_locked_i(locked), .sft_stat_safety_i(S[0])
    );

    // value loaded into the counter on a CH_LOAD write = the byte-merged LOAD
    // register value (same PSTRB merge the register block applies)
    wire [31:0] bmask = {{8{pstrb[3]}}, {8{pstrb[2]}}, {8{pstrb[1]}}, {8{pstrb[0]}}};

    // R8: in DUAL mode channel 1 takes every control input from channel 0
    wire        dual = S & dual_q;
    wire [1:0]  c_wr  = {dual ? load_wr[0] : load_wr[1], load_wr[0]};
    wire [31:0] c_val [0:1];
    wire [31:0] c_rld [0:1];
    wire [1:0]  c_en  = {dual ? en[0] : en[1], en[0]};
    wire [1:0]  c_md  [0:1];
    wire [7:0]  c_ps  [0:1];
    assign c_val[0] = (load_q[0] & ~bmask) | (pwdata & bmask);
    assign c_val[1] = dual ? c_val[0] : ((load_q[1] & ~bmask) | (pwdata & bmask));
    assign c_rld[0] = load_q[0];
    assign c_rld[1] = dual ? load_q[0] : load_q[1];
    assign c_md[0]  = mode[0];
    assign c_md[1]  = dual ? mode[0] : mode[1];
    assign c_ps[0]  = presc[0];
    assign c_ps[1]  = dual ? presc[0] : presc[1];

    genvar c;
    generate for (c = 0; c < 2; c = c + 1) begin : g_ch
        apb_timer_ch u_ch (
            .clk(pclk), .rst_n(presetn),
            .load_wr(c_wr[c]), .load_val(c_val[c]), .reload(c_rld[c]),
            .en(c_en[c]), .halt(dbg_halt_i), .mode(c_md[c]), .presc(c_ps[c]),
            .value(value[c]), .expire(exp_ev[c]), .en_clr(en_hwe[c])
        );
    end endgenerate

    generate if (S) begin : g_safe
        // ---- R8 comparator: armed by the first CH_LOAD0 write in DUAL mode
        reg armed_q, cmperr_q;
        always @(posedge pclk or negedge presetn)
            if (!presetn)                      armed_q <= 1'b0;
            else if (!dual)                    armed_q <= 1'b0;
            else if (load_wr[0])               armed_q <= 1'b1;
        always @(posedge pclk or negedge presetn)
            if (!presetn) cmperr_q <= 1'b0;
            else if (armed_q && ((value[0] != value[1]) || (exp_ev[0] != exp_ev[1])))
                          cmperr_q <= 1'b1;
        assign armed  = armed_q;
        assign cmperr = cmperr_q;

        // ---- R7 parity, one bit per protected register (EN excluded: the
        //      one-shot mode clears it in hardware)
        localparam NP = 6;
        wire [NP-1:0] wr  = {sft_lock_wr, sft_ctrl_wr, ctrl_wr[1], ctrl_wr[0], load_wr[1], load_wr[0]};
        wire [NP-1:0] par = {lock_q, dual_q, ^{presc[1], ie[1], mode[1]}, ^{presc[0], ie[0], mode[0]},
                             ^load_q[1], ^load_q[0]};
        reg  [NP-1:0] wr_d, ref_p;
        reg           perr_q;
        always @(posedge pclk or negedge presetn)
            if (!presetn) begin
                wr_d <= {NP{1'b0}}; ref_p <= {NP{1'b0}}; perr_q <= 1'b0;
            end else begin
                wr_d  <= wr;
                ref_p <= (ref_p & ~wr_d) | (par & wr_d);
                if (|((par ^ ref_p) & ~wr_d)) perr_q <= 1'b1;
            end
        assign perr   = perr_q;
        assign locked = lock_q;
    end else begin : g_nosafe
        assign armed = 1'b0; assign cmperr = 1'b0; assign perr = 1'b0; assign locked = 1'b0;
    end endgenerate

    assign safety_req_o = S & (perr | cmperr);
    assign irq_o = |(is_q & ie);
endmodule

// one channel
module apb_timer_ch (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        load_wr,     // LOAD written this cycle (value on load_val)
    input  wire [31:0] load_val,
    input  wire [31:0] reload,      // stored LOAD
    input  wire        en,
    input  wire        halt,
    input  wire [1:0]  mode,
    input  wire [7:0]  presc,
    output reg  [31:0] value,
    output wire        expire,      // 1-cycle pulse when counter passes 0
    output wire        en_clr       // one-shot completion: clear CTRL.EN
);
    localparam [1:0] M_ONESHOT = 2'd1, M_FREERUN = 2'd2;
    reg  [7:0] pcnt;
    wire       tick = en & ~halt & (pcnt == presc);
    wire       at0  = (value == 32'h0);
    assign expire = tick & at0;
    assign en_clr = expire & (mode == M_ONESHOT);

    always @(posedge clk or negedge rst_n)
        if (!rst_n)                pcnt <= 8'h0;
        else if (load_wr || !en)   pcnt <= 8'h0;
        else if (!halt)            pcnt <= (pcnt == presc) ? 8'h0 : pcnt + 8'h1;

    always @(posedge clk or negedge rst_n)
        if (!rst_n)       value <= 32'h0;
        else if (load_wr) value <= load_val;
        else if (tick) begin
            if (!at0)                    value <= value - 32'h1;
            else if (mode == M_FREERUN)  value <= 32'hFFFF_FFFF;
            else if (mode == M_ONESHOT)  value <= 32'h0;
            else                         value <= reload;
        end
endmodule
`default_nettype wire
