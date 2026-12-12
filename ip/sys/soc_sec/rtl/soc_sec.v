// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// soc_sec -- security controller (ASIL B plan R13/R14/R15), APB slot 10.
//   * lifecycle decode of lc_state_i (OTP, AOU-OTP-1): 0xA5 DEV, 0xC3 RMA,
//     every other value PROD. Until otp_valid_i the state reads PROD.
//   * debug authentication for dm (AUTH=1)                    HSR: HSR-DBG-01
//       DEV  : authenticated, SBA enabled
//       PROD : never authenticated, SBA off, authdata ignored
//       RMA  : the debugger writes a 256-bit token as 8 authdata words (first
//              word = token bits 255:224); the token is hashed with SHA-256
//              and compared with otp_dbg_unlock_hash_i. Match -> authenticated
//              until POR. Mismatch -> fail count + 1 and a lock-out wait of
//              2^(AUTH_DLY_LOG2 + fails) clocks; AUTH_MAX_FAILS mismatches lock
//              authentication until POR.                       HSR: HSR-DBG-02
//   * hardware SHA-256 for the boot ROM (R15), double-buffered message block.
//   * POR-domain boot record and one-shot key / record locks for the ROM.
// Reset domains: por_rst_n (lifecycle, authentication, SHA engine, BOOT_STAT)
// and sys_rst_n (APB registers, software SHA state). Both deassert
// synchronously to clk (soc_rstgen).
// ---------------------------------------------------------------------------
`default_nettype none
module soc_sec #(
    parameter integer AUTH_DLY_LOG2  = 16,   // first lock-out wait 2^(16+1) clocks
    parameter integer AUTH_MAX_FAILS = 8
) (
    input  wire         clk,
    input  wire         por_rst_n,
    input  wire         sys_rst_n,
    // APB4 slave (slot 10)
    input  wire         psel,
    input  wire         penable,
    input  wire         pwrite,
    input  wire [11:0]  paddr,
    input  wire [31:0]  pwdata,
    input  wire [3:0]   pstrb,
    output wire [31:0]  prdata,
    output wire         pready,
    output wire         pslverr,
    // OTP / eFuse values from the integrator (static after otp_valid_i)
    input  wire [7:0]   lc_state_i,
    input  wire         otp_valid_i,
    input  wire [255:0] otp_rot_key_hash_i,
    input  wire [255:0] otp_dbg_unlock_hash_i,
    input  wire [31:0]  otp_min_version_i,
    // to dm (AUTH=1)
    output wire         dbg_authenticated_o,
    output wire         dbg_authbusy_o,
    output wire         dbg_sba_en_o,
    input  wire         dbg_authdata_we_i,
    input  wire [31:0]  dbg_authdata_wdata_i,
    output wire [31:0]  dbg_authdata_rdata_o,
    // to the safety WDT (HSR-WDT-06) and safety logic
    output wire         lc_prod_o,       // 1 unless the lifecycle is DEV or RMA
    output reg          sec_viol_o,      // 1-clock pulse: auth lock-out or bad lifecycle code
    output wire         irq_o            // level, PLIC 12
);
    localparam [7:0] LC_DEV = 8'hA5, LC_PROD = 8'h5A, LC_RMA = 8'hC3;
    localparam [255:0] IV = {32'h6a09e667, 32'hbb67ae85, 32'h3c6ef372, 32'ha54ff53a,
                             32'h510e527f, 32'h9b05688c, 32'h1f83d9ab, 32'h5be0cd19};
    localparam integer FW = 4;     // fail counter width (AUTH_MAX_FAILS <= 15)
    localparam integer DW = AUTH_DLY_LOG2 + AUTH_MAX_FAILS + 1;
    localparam [FW-1:0] MAXF = AUTH_MAX_FAILS;

    // ---------------------------------------------------------- lifecycle
    wire lc_dev  = otp_valid_i && (lc_state_i == LC_DEV);
    wire lc_rma  = otp_valid_i && (lc_state_i == LC_RMA);
    wire lc_bad  = otp_valid_i && !(lc_state_i == LC_DEV || lc_state_i == LC_RMA ||
                                    lc_state_i == LC_PROD);
    assign lc_prod_o = !(lc_dev || lc_rma);
    wire [1:0] lc_code = lc_dev ? 2'd0 : lc_rma ? 2'd2 : 2'd1;

    // ---------------------------------------------------------- SHA engine
    wire         eng_busy, eng_done;
    wire [255:0] eng_h_o;
    reg          eng_owner_auth;          // POR: block in flight belongs to authentication
    reg  [255:0] h_sw;                    // software chaining value (sys domain)
    wire [511:0] sw_blk;
    reg          sw_pend, sw_inflight;    // sys domain
    reg          auth_req;                // POR: token complete, waiting for the engine
    reg  [255:0] tok;
    // no start in the done cycle: h_o of the finished block is read with its own h_i
    wire auth_go = auth_req && !eng_busy && !eng_done;
    wire sw_go   = sw_pend && !eng_busy && !eng_done && !auth_req;   // sw_pend is 0 in system reset
    wire [511:0] auth_blk = {tok, 32'h8000_0000, 192'h0, 32'h0000_0100};
    reg  [511:0] eng_blk_mux;
    always @* eng_blk_mux = auth_go ? auth_blk : sw_blk;
    // h_i must hold from start to done: select by the start request, then by owner.
    wire use_iv = auth_go || ((eng_busy || eng_done) && eng_owner_auth);
    sha256_core u_sha (
        .clk(clk), .rst_n(por_rst_n), .start_i(auth_go || sw_go),
        .h_i(use_iv ? IV : h_sw), .blk_i(eng_blk_mux),
        .busy_o(eng_busy), .done_o(eng_done), .h_o(eng_h_o)
    );
    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) eng_owner_auth <= 1'b0;
        else if (auth_go) eng_owner_auth <= 1'b1;
        else if (sw_go)   eng_owner_auth <= 1'b0;
    end

    // ---------------------------------------------------------- registers
    wire        key_lock, boot_lock, boot_rec_wr, sha_ctrl_wr, sha_start, sha_init;
    wire [31:0] boot_rec_val;
    wire        is_sha_done, is_auth_fail, is_auth_ok, is_lockout;
    wire        ie_sha_done, ie_auth_fail, ie_auth_ok, ie_lockout;
    reg  [31:0] boot_stat;
    reg  [FW-1:0] fails;
    reg         unlocked, lockout, auth_wait;
    reg         ev_fail, ev_ok, ev_lockout;     // POR-domain 1-clock events
    wire [31:0] m [0:15];
    wire [255:0] rot = key_lock ? 256'h0 : otp_rot_key_hash_i;

    assign sw_blk = {m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7],
                     m[8], m[9], m[10], m[11], m[12], m[13], m[14], m[15]};

    soc_sec_regs u_regs (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .pstrb(pstrb), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .status_sha_auth_i(eng_busy && eng_owner_auth),
        .status_sha_pend_i(sw_pend),
        .status_sha_busy_i(sw_inflight),
        .status_auth_fails_i(fails),
        .status_auth_busy_i(dbg_authbusy_o),
        .status_auth_lockout_i(lockout),
        .status_dbg_unlocked_i(dbg_authenticated_o),
        .status_otp_valid_i(otp_valid_i),
        .status_lc_bad_i(lc_bad),
        .status_lc_i(lc_code),
        .ctrl_boot_lock_q(boot_lock), .ctrl_boot_lock_clr(1'b0),
        .ctrl_key_lock_q(key_lock),   .ctrl_key_lock_clr(1'b0),
        .boot_stat_val_i(boot_stat),
        .boot_rec_wr(boot_rec_wr), .boot_rec_val_pulse(boot_rec_val),
        .min_version_val_i(key_lock ? 32'h0 : otp_min_version_i),
        .is_lockout_q(is_lockout),     .is_lockout_set(ev_lockout),
        .is_auth_ok_q(is_auth_ok),     .is_auth_ok_set(ev_ok),
        .is_auth_fail_q(is_auth_fail), .is_auth_fail_set(ev_fail),
        .is_sha_done_q(is_sha_done),   .is_sha_done_set(eng_done && !eng_owner_auth && sw_inflight),
        .ie_lockout_q(ie_lockout), .ie_auth_ok_q(ie_auth_ok),
        .ie_auth_fail_q(ie_auth_fail), .ie_sha_done_q(ie_sha_done),
        .rot_hash0_val_i(rot[255:224]), .rot_hash1_val_i(rot[223:192]),
        .rot_hash2_val_i(rot[191:160]), .rot_hash3_val_i(rot[159:128]),
        .rot_hash4_val_i(rot[127:96]),  .rot_hash5_val_i(rot[95:64]),
        .rot_hash6_val_i(rot[63:32]),   .rot_hash7_val_i(rot[31:0]),
        .sha_ctrl_wr(sha_ctrl_wr), .sha_ctrl_start_pulse(sha_start), .sha_ctrl_init_pulse(sha_init),
        .sha_msg0_val_q(m[0]),   .sha_msg1_val_q(m[1]),   .sha_msg2_val_q(m[2]),   .sha_msg3_val_q(m[3]),
        .sha_msg4_val_q(m[4]),   .sha_msg5_val_q(m[5]),   .sha_msg6_val_q(m[6]),   .sha_msg7_val_q(m[7]),
        .sha_msg8_val_q(m[8]),   .sha_msg9_val_q(m[9]),   .sha_msg10_val_q(m[10]), .sha_msg11_val_q(m[11]),
        .sha_msg12_val_q(m[12]), .sha_msg13_val_q(m[13]), .sha_msg14_val_q(m[14]), .sha_msg15_val_q(m[15]),
        .sha_digest0_val_i(h_sw[255:224]), .sha_digest1_val_i(h_sw[223:192]),
        .sha_digest2_val_i(h_sw[191:160]), .sha_digest3_val_i(h_sw[159:128]),
        .sha_digest4_val_i(h_sw[127:96]),  .sha_digest5_val_i(h_sw[95:64]),
        .sha_digest6_val_i(h_sw[63:32]),   .sha_digest7_val_i(h_sw[31:0])
    );
    assign irq_o = (is_sha_done && ie_sha_done) || (is_auth_fail && ie_auth_fail) ||
                   (is_auth_ok && ie_auth_ok) || (is_lockout && ie_lockout);

    // software SHA state (system reset domain)
    always @(posedge clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            h_sw <= IV; sw_pend <= 1'b0; sw_inflight <= 1'b0;
        end else begin
            if (eng_done && !eng_owner_auth && sw_inflight) begin
                h_sw <= eng_h_o;
                sw_inflight <= 1'b0;
            end
            if (sw_go) begin
                sw_pend <= 1'b0;
                sw_inflight <= 1'b1;
            end
            if (sha_ctrl_wr && sha_init && !sw_pend && !sw_inflight) h_sw <= IV;
            if (sha_ctrl_wr && sha_start && !sw_pend) sw_pend <= 1'b1;
        end
    end

    // boot record (POR domain, written only with a full-word write)
    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) boot_stat <= 32'h0;
        else if (boot_rec_wr && !boot_lock && (&pstrb)) boot_stat <= boot_rec_val;
    end

    // ---------------------------------------------------------- authentication
    reg [3:0]    wcnt;
    reg [DW-1:0] dly;
    wire auth_accept = dbg_authdata_we_i && lc_rma && !unlocked && !lockout &&
                       !auth_req && !(eng_busy && eng_owner_auth) && !auth_wait;
    wire auth_done   = eng_done && eng_owner_auth;
    wire match       = (eng_h_o == otp_dbg_unlock_hash_i);
    reg  lc_bad_seen;
    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) begin
            tok <= 256'h0; wcnt <= 4'd0; auth_req <= 1'b0; unlocked <= 1'b0;
            fails <= {FW{1'b0}}; lockout <= 1'b0; auth_wait <= 1'b0; dly <= {DW{1'b0}};
            ev_fail <= 1'b0; ev_ok <= 1'b0; ev_lockout <= 1'b0;
            sec_viol_o <= 1'b0; lc_bad_seen <= 1'b0;
        end else begin
            ev_fail <= 1'b0; ev_ok <= 1'b0; ev_lockout <= 1'b0; sec_viol_o <= 1'b0;
            if (auth_accept) begin
                tok  <= {tok[223:0], dbg_authdata_wdata_i};
                wcnt <= wcnt + 4'd1;
                if (wcnt == 4'd7) auth_req <= 1'b1;
            end
            if (auth_go) auth_req <= 1'b0;
            if (auth_done) begin
                tok  <= 256'h0;                 // zeroize the token
                wcnt <= 4'd0;
                if (match) begin
                    unlocked <= 1'b1;
                    ev_ok    <= 1'b1;
                end else begin
                    fails   <= fails + 1'b1;
                    ev_fail <= 1'b1;
                    if (fails + 1'b1 >= MAXF) begin
                        lockout    <= 1'b1;
                        ev_lockout <= 1'b1;
                        sec_viol_o <= 1'b1;
                    end else begin
                        auth_wait <= 1'b1;
                        dly <= {{(DW-1){1'b0}}, 1'b1} << (AUTH_DLY_LOG2 + fails + 1);
                    end
                end
            end
            if (auth_wait) begin
                if (dly == {DW{1'b0}}) auth_wait <= 1'b0;
                else dly <= dly - 1'b1;
            end
            if (lc_bad && !lc_bad_seen) begin
                lc_bad_seen <= 1'b1;
                sec_viol_o  <= 1'b1;
            end
        end
    end

    assign dbg_authenticated_o  = lc_dev || (lc_rma && unlocked);
    assign dbg_sba_en_o         = dbg_authenticated_o;
    // busy = authdata writes are not accepted now (hashing or lock-out wait)
    assign dbg_authbusy_o       = auth_req || ((eng_busy || eng_done) && eng_owner_auth) || auth_wait;
    // authdata read: [3:0] words received, [11:8] fails, [16] lock-out, [17] waiting, [18] unlocked
    assign dbg_authdata_rdata_o = {13'd0, dbg_authenticated_o, auth_wait, lockout,
                                   4'd0, fails, 4'd0, wcnt};

    // synthesis translate_off
    initial if (AUTH_MAX_FAILS < 1 || AUTH_MAX_FAILS > 15)
        $fatal(1, "soc_sec: AUTH_MAX_FAILS must be 1..15");
    // synthesis translate_on
endmodule
`default_nettype wire
