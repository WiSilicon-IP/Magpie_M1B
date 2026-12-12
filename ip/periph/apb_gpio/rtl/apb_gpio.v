// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// apb_gpio -- 32-pin APB4 GPIO, clean-room design.
//   Per-pin direction, atomic set/clear/toggle, 2-flop input synchronizer,
//   level (high/low) or edge (rising/falling/both) interrupts.
//   Register map: regs/apb_gpio.yaml (block generated into apb_gpio_regs.v).
//
//   Safety extension (SAFETY=1, ASIL B; default 0 = v1.0 behaviour):
//     HSR-GPIO-01 (R5) safety_err_i=1 -> gpio_o/gpio_oe switch to SAFE_VAL/SAFE_OE
//     HSR-GPIO-02 (R6) driven value vs synchronised pad input, mismatch held
//                      longer than RB_FILT -> RB_ERR (+irq, optional safety_req_o)
//     HSR-GPIO-03 (R7) one-time SFT_LOCK of the configuration registers and
//                      per-register parity; parity error -> PERR + safety_req_o
// ---------------------------------------------------------------------------
`default_nettype none
module apb_gpio #(
    parameter integer SAFETY = 0         // 1 = R5/R6/R7 safety mechanisms present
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
    // pins
    input  wire [31:0] gpio_i,
    output wire [31:0] gpio_o,
    output wire [31:0] gpio_oe,
    // interrupt (active high, level)
    output wire        irq_o,
    // safety (SAFETY=1; ignored / tied 0 otherwise)
    input  wire        safety_err_i,  // 1 = system safety error: drive the safe state
    output wire        safety_req_o   // 1 = parity error (or read-back error if SFT_CTRL.RBREQ)
);
    localparam S = (SAFETY != 0);

    wire [31:0] din, dout, set_m, clr_m, tgl_m, oe, ie, itype, ipol, iboth, is_q;
    reg  [31:0] din_d;
    wire [31:0] is_set;
    wire [31:0] safe_val, safe_oe, rb_en, rb_err_q;
    wire [15:0] rb_filt;
    wire        rbreq, rbie, lock_q;
    wire        oe_wr, ie_wr, itype_wr, ipol_wr, iboth_wr;
    wire        safe_val_wr, safe_oe_wr, rb_en_wr, rb_filt_wr, sft_ctrl_wr, sft_lock_wr;
    wire [31:0] rb_set;
    wire        perr, safe_act, locked;

    apb_gpio_regs u_regs (
        .pclk(pclk), .presetn(presetn), .pclken(pclken),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .pstrb(pstrb), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .wprot_i(locked),
        .din_val_i(din),
        .dout_val_q(dout),
        .dout_val_hwe(|{set_m, clr_m, tgl_m}),
        .dout_val_hwd(((dout | set_m) & ~clr_m) ^ tgl_m),
        .dout_set_val_pulse(set_m),
        .dout_clr_val_pulse(clr_m),
        .dout_tgl_val_pulse(tgl_m),
        .oe_wr(oe_wr),         .oe_val_q(oe),
        .ie_wr(ie_wr),         .ie_val_q(ie),
        .itype_wr(itype_wr),   .itype_val_q(itype),
        .ipol_wr(ipol_wr),     .ipol_val_q(ipol),
        .iboth_wr(iboth_wr),   .iboth_val_q(iboth),
        .is_val_q(is_q),
        .is_val_set(is_set),
        .safe_val_wr(safe_val_wr), .safe_val_val_q(safe_val),
        .safe_oe_wr(safe_oe_wr),   .safe_oe_val_q(safe_oe),
        .rb_en_wr(rb_en_wr),       .rb_en_val_q(rb_en),
        .rb_filt_wr(rb_filt_wr),   .rb_filt_cyc_q(rb_filt),
        .rb_err_val_q(rb_err_q),   .rb_err_val_set(rb_set),
        .sft_ctrl_wr(sft_ctrl_wr), .sft_ctrl_rbreq_q(rbreq), .sft_ctrl_rbie_q(rbie),
        .sft_lock_wr(sft_lock_wr), .sft_lock_lock_q(lock_q), .sft_lock_lock_clr(1'b0),
        .sft_stat_perr_i(perr), .sft_stat_locked_i(locked),
        .sft_stat_safe_act_i(safe_act), .sft_stat_safety_i(S[0])
    );

    magpie_sync2 #(.W(32)) u_sync (.clk(pclk), .rst_n(presetn), .d(gpio_i), .q(din));

    always @(posedge pclk or negedge presetn)
        if (!presetn) din_d <= 32'h0;
        else          din_d <= din;

    wire [31:0] rise  =  din & ~din_d;
    wire [31:0] fall  = ~din &  din_d;
    wire [31:0] edge_ev = (iboth & (rise | fall)) | (~iboth & ipol & rise) | (~iboth & ~ipol & fall);
    wire [31:0] lvl_ev  = ~(din ^ ipol);          // din == ipol
    assign is_set = (itype & edge_ev) | (~itype & lvl_ev);

    // ------------------------------------------------------------ R5 safe state
    assign safe_act = S & safety_err_i;
    wire [31:0] o_eff  = safe_act ? safe_val : dout;
    wire [31:0] oe_eff = safe_act ? safe_oe  : oe;
    assign gpio_o  = o_eff;
    assign gpio_oe = oe_eff;

    // ------------------------------------------------------------ R6 read-back
    // din is gpio_i delayed by the 2-flop synchroniser: compare it with the
    // driven value delayed by the same 2 cycles. A mismatch on any enabled
    // output must persist longer than RB_FILT cycles before it is recorded.
    generate if (S) begin : g_rb
        reg [31:0] o_d1, o_d2, oe_d1, oe_d2;
        reg [15:0] rb_cnt;
        always @(posedge pclk or negedge presetn)
            if (!presetn) begin o_d1 <= 32'h0; o_d2 <= 32'h0; oe_d1 <= 32'h0; oe_d2 <= 32'h0; end
            else begin o_d1 <= o_eff; o_d2 <= o_d1; oe_d1 <= oe_eff; oe_d2 <= oe_d1; end
        wire [31:0] mism = rb_en & oe_d2 & (din ^ o_d2);
        wire        any  = |mism;
        always @(posedge pclk or negedge presetn)
            if (!presetn)                rb_cnt <= 16'h0;
            else if (!any)               rb_cnt <= 16'h0;
            else if (rb_cnt != 16'hFFFF) rb_cnt <= rb_cnt + 16'h1;
        assign rb_set = (any && rb_cnt >= rb_filt) ? mism : 32'h0;
    end else begin : g_no_rb
        assign rb_set = 32'h0;
    end endgenerate

    // ------------------------------------------------------------ R7 lock + parity
    // One parity bit per protected register, captured the cycle after each
    // accepted SW write (the register value is updated by then) and compared
    // continuously; any difference is a storage fault (sticky until reset).
    localparam NP = 11;
    generate if (S) begin : g_par
        wire [NP-1:0] wr  = {sft_lock_wr, sft_ctrl_wr, rb_filt_wr, rb_en_wr, safe_oe_wr,
                             safe_val_wr, iboth_wr, ipol_wr, itype_wr, ie_wr, oe_wr};
        wire [NP-1:0] par = {lock_q, ^{rbreq, rbie}, ^rb_filt, ^rb_en, ^safe_oe,
                             ^safe_val, ^iboth, ^ipol, ^itype, ^ie, ^oe};
        reg  [NP-1:0] wr_d, ref_p;
        reg           perr_q;
        always @(posedge pclk or negedge presetn)
            if (!presetn) begin
                wr_d   <= {NP{1'b0}};
                // parity of the reset values: RB_FILT = 0x10 -> 1, all others 0
                ref_p  <= 11'b001_0000_0000;
                perr_q <= 1'b0;
            end else begin
                wr_d  <= wr;
                ref_p <= (ref_p & ~wr_d) | (par & wr_d);
                if (|((par ^ ref_p) & ~wr_d)) perr_q <= 1'b1;
            end
        assign perr   = perr_q;
        assign locked = lock_q;
    end else begin : g_no_par
        assign perr   = 1'b0;
        assign locked = 1'b0;
    end endgenerate

    assign safety_req_o = S & (perr | (rbreq & |rb_err_q));
    assign irq_o = |(is_q & ie) | (S & rbie & |rb_err_q);

endmodule
`default_nettype wire
