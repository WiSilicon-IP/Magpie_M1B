// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_xbar.v -- NM x NS AXI4 crossbar (Magpie_M1A v2 bus line, M3)
// -----------------------------------------------------------------------------
// * Full AXI4 (INCR/WRAP/FIXED bursts, AxLEN up to 255), no QoS/REGION/USER.
// * Address decode per master on AxADDR: slave i is hit when
//       (AxADDR & S_MASK[i]) == S_BASE[i]     (lowest index wins on overlap).
//   No hit -> internal per-master DECERR slave (axi_xbar_decerr).
// * Slave-side ID = {master_index, master_ID}  (IDW + MIW bits); responses are
//   routed back on the upper MIW bits.
// * Ordering rule (deadlock/reorder free without ID tables): every master may
//   keep up to MAXO transactions outstanding per direction, but only towards
//   ONE target at a time. A request to a different target stalls until the
//   outstanding count of that direction drains to 0.
// * Write data: each slave port owns a "write slot". The slot is taken by the
//   AW winner and released after BOTH the AW handshake and the WLAST handshake
//   (any order), so W may be presented together with AW (slaves that wait for
//   AWVALID+WVALID before AWREADY are supported) and W never interleaves.
// * Arbitration: round-robin per slave port and channel (AR, AW+W). A grant
//   that is presented (VALID high) is locked until its handshake, so
//   VALID/payload stay stable as required by AXI.
// * Purely combinational datapath (no register slice): 0-cycle latency.
//
// Default map (Magpie_M1A v2 address-map proposal, NS = 5):
//   s0 Boot ROM  0x0000_0000  16 KB
//   s1 SRAM      0x2000_0000 128 KB
//   s2 CLINT     0x0200_0000  64 KB
//   s3 PLIC      0x0C00_0000  64 MB window (0x0C00_0000..0x0FFF_FFFF)
//   s4 APB       0x1000_0000  64 KB  (axi2apb)
// Magpie_M1A (Harvard core, single outstanding per port):
//   m0 = M_AXI_I, m1 = M_AXI_D, CONN = {5'b11111, 5'b00011}
//   (I-side reaches only ROM and SRAM; everything else is DECERR)
// =============================================================================

`default_nettype none

module axi_xbar #(
    parameter integer NM   = 2,
    parameter integer NS   = 5,
    parameter integer IDW  = 4,
    parameter integer AW   = 32,
    parameter integer DW   = 32,
    parameter integer MAXO = 4,
    parameter [NS*AW-1:0] S_BASE = {32'h1000_0000, 32'h0C00_0000, 32'h0200_0000,
                                    32'h2000_0000, 32'h0000_0000},
    parameter [NS*AW-1:0] S_MASK = {32'hFFFF_0000, 32'hFC00_0000, 32'hFFFF_0000,
                                    32'hFFFE_0000, 32'hFFFF_C000},
    // connectivity: bit [m*NS + s] = 1 -> master m can reach slave s.
    // A cleared bit makes that window DECERR for master m and lets synthesis
    // remove the path (e.g. Harvard I-side: ROM + SRAM only).
    parameter [NM*NS-1:0] CONN = {NM*NS{1'b1}},
    // interface protection (safety mechanism R11, see axi_par_lib.v):
    //   0 = off (default, identical to the unprotected crossbar; *chk outputs 0)
    //   1 = payload parity: AW/AR address+control, W data+strobe, B/R response
    //   2 = 1 + VALID/READY inverted-copy checks and handshake monitors
    parameter integer PARITY = 0,
    // derived -- do not override
    parameter integer MIW  = (NM > 1) ? $clog2(NM) : 1,
    parameter integer SIDW = IDW + MIW,
    parameter integer SW   = $clog2(NS + 1),
    parameter integer CW   = $clog2(MAXO + 1),
    parameter integer SBW  = DW / 8,
    parameter integer IDC  = (IDW + 7) / 8,
    parameter integer SIDC = (SIDW + 7) / 8,
    parameter integer AXCK = AW / 8 + IDC + 3,      // master-side AW/AR check bits
    parameter integer SXCK = AW / 8 + SIDC + 3,     // slave-side  AW/AR check bits
    parameter integer WCK  = DW / 8 + 1,
    parameter integer BCK  = IDC + 1,
    parameter integer SBCK = SIDC + 1,
    parameter integer RCK  = DW / 8 + IDC + 1,
    parameter integer SRCK = DW / 8 + SIDC + 1
) (
    input  wire                 clk,
    input  wire                 rst_n,

    // ---------------- slave interfaces (connect to masters) ----------------
    input  wire [NM*IDW-1:0]    s_axi_awid,
    input  wire [NM*AW-1:0]     s_axi_awaddr,
    input  wire [NM*8-1:0]      s_axi_awlen,
    input  wire [NM*3-1:0]      s_axi_awsize,
    input  wire [NM*2-1:0]      s_axi_awburst,
    input  wire [NM-1:0]        s_axi_awlock,
    input  wire [NM*4-1:0]      s_axi_awcache,
    input  wire [NM*3-1:0]      s_axi_awprot,
    input  wire [NM-1:0]        s_axi_awvalid,
    output wire [NM-1:0]        s_axi_awready,
    input  wire [NM*DW-1:0]     s_axi_wdata,
    input  wire [NM*SBW-1:0]    s_axi_wstrb,
    input  wire [NM-1:0]        s_axi_wlast,
    input  wire [NM-1:0]        s_axi_wvalid,
    output wire [NM-1:0]        s_axi_wready,
    output wire [NM*IDW-1:0]    s_axi_bid,
    output wire [NM*2-1:0]      s_axi_bresp,
    output wire [NM-1:0]        s_axi_bvalid,
    input  wire [NM-1:0]        s_axi_bready,
    input  wire [NM*IDW-1:0]    s_axi_arid,
    input  wire [NM*AW-1:0]     s_axi_araddr,
    input  wire [NM*8-1:0]      s_axi_arlen,
    input  wire [NM*3-1:0]      s_axi_arsize,
    input  wire [NM*2-1:0]      s_axi_arburst,
    input  wire [NM-1:0]        s_axi_arlock,
    input  wire [NM*4-1:0]      s_axi_arcache,
    input  wire [NM*3-1:0]      s_axi_arprot,
    input  wire [NM-1:0]        s_axi_arvalid,
    output wire [NM-1:0]        s_axi_arready,
    output wire [NM*IDW-1:0]    s_axi_rid,
    output wire [NM*DW-1:0]     s_axi_rdata,
    output wire [NM*2-1:0]      s_axi_rresp,
    output wire [NM-1:0]        s_axi_rlast,
    output wire [NM-1:0]        s_axi_rvalid,
    input  wire [NM-1:0]        s_axi_rready,

    // ---------------- master interfaces (connect to slaves) ----------------
    output wire [NS*SIDW-1:0]   m_axi_awid,
    output wire [NS*AW-1:0]     m_axi_awaddr,
    output wire [NS*8-1:0]      m_axi_awlen,
    output wire [NS*3-1:0]      m_axi_awsize,
    output wire [NS*2-1:0]      m_axi_awburst,
    output wire [NS-1:0]        m_axi_awlock,
    output wire [NS*4-1:0]      m_axi_awcache,
    output wire [NS*3-1:0]      m_axi_awprot,
    output wire [NS-1:0]        m_axi_awvalid,
    input  wire [NS-1:0]        m_axi_awready,
    output wire [NS*DW-1:0]     m_axi_wdata,
    output wire [NS*SBW-1:0]    m_axi_wstrb,
    output wire [NS-1:0]        m_axi_wlast,
    output wire [NS-1:0]        m_axi_wvalid,
    input  wire [NS-1:0]        m_axi_wready,
    input  wire [NS*SIDW-1:0]   m_axi_bid,
    input  wire [NS*2-1:0]      m_axi_bresp,
    input  wire [NS-1:0]        m_axi_bvalid,
    output wire [NS-1:0]        m_axi_bready,
    output wire [NS*SIDW-1:0]   m_axi_arid,
    output wire [NS*AW-1:0]     m_axi_araddr,
    output wire [NS*8-1:0]      m_axi_arlen,
    output wire [NS*3-1:0]      m_axi_arsize,
    output wire [NS*2-1:0]      m_axi_arburst,
    output wire [NS-1:0]        m_axi_arlock,
    output wire [NS*4-1:0]      m_axi_arcache,
    output wire [NS*3-1:0]      m_axi_arprot,
    output wire [NS-1:0]        m_axi_arvalid,
    input  wire [NS-1:0]        m_axi_arready,
    input  wire [NS*SIDW-1:0]   m_axi_rid,
    input  wire [NS*DW-1:0]     m_axi_rdata,
    input  wire [NS*2-1:0]      m_axi_rresp,
    input  wire [NS-1:0]        m_axi_rlast,
    input  wire [NS-1:0]        m_axi_rvalid,
    output wire [NS-1:0]        m_axi_rready,

    // ---------------- interface protection (PARITY > 0) ----------------
    // payload check bits, layouts in axi_par_lib.v; outputs are 0 when PARITY=0
    input  wire [NM*AXCK-1:0]   s_axi_awchk,
    input  wire [NM*WCK-1:0]    s_axi_wchk,
    output wire [NM*BCK-1:0]    s_axi_bchk,
    input  wire [NM*AXCK-1:0]   s_axi_archk,
    output wire [NM*RCK-1:0]    s_axi_rchk,
    output wire [NS*SXCK-1:0]   m_axi_awchk,
    output wire [NS*WCK-1:0]    m_axi_wchk,
    input  wire [NS*SBCK-1:0]   m_axi_bchk,
    output wire [NS*SXCK-1:0]   m_axi_archk,
    input  wire [NS*SRCK-1:0]   m_axi_rchk,
    // handshake checks (PARITY = 2), 5 bits per port, inverted copies:
    //   s_axi_hchk_in [m*5 +: 5] = ~{rready, bready, arvalid, wvalid, awvalid}
    //   s_axi_hchk_out[m*5 +: 5] = ~{rvalid, bvalid, arready, wready, awready}
    //   m_axi_hchk_out[s*5 +: 5] = ~{rready, bready, arvalid, wvalid, awvalid}
    //   m_axi_hchk_in [s*5 +: 5] = ~{rvalid, bvalid, arready, wready, awready}
    input  wire [NM*5-1:0]      s_axi_hchk_in,
    output wire [NM*5-1:0]      s_axi_hchk_out,
    output wire [NS*5-1:0]      m_axi_hchk_out,
    input  wire [NS*5-1:0]      m_axi_hchk_in,
    // self-test injection (from SYSCTL SAFETY_INJ): while high, the checker
    // compare is inverted so every valid beat on that path flags an error
    //   [0] master-port request checks (AW/AR/W)  [1] slave-port response checks (B/R)
    input  wire [1:0]           par_inj_i,
    // registered error pulse: high in the cycle after any check fails
    output wire                 par_err_o
);

    // -------------------------------------------------------------------------
    // helpers
    // -------------------------------------------------------------------------
    // parity of the master-index bits that land in byte k of the slave-side ID
    // (slave ID = {master_index, master_ID}; index bit j sits at IDW + j)
    function idxp;
        input [MIW-1:0] g;
        input integer   k;
        integer j;
        begin
            idxp = 1'b0;
            for (j = 0; j < MIW; j = j + 1)
                if (((IDW + j) / 8) == k) idxp = idxp ^ g[j];
        end
    endfunction

    function [SW-1:0] decode;
        input [AW-1:0] a;
        input [NS-1:0] conn;      // slaves this master may reach
        integer i;
        reg [31:0] iv;
        begin
            iv     = NS;
            decode = iv[SW-1:0];
            for (i = NS - 1; i >= 0; i = i - 1)
                if (conn[i] && ((a & S_MASK[i*AW +: AW]) == S_BASE[i*AW +: AW])) begin
                    iv     = i;
                    decode = iv[SW-1:0];
                end
        end
    endfunction

    // round-robin: first requester after 'last' (cyclic)
    function [MIW-1:0] rr_pick;
        input [NM-1:0]  req;
        input [MIW-1:0] last;
        integer i;
        reg [31:0] k;
        reg found;
        begin
            rr_pick = last;
            found   = 1'b0;
            for (i = 1; i <= NM; i = i + 1) begin
                k = last + i;
                if (k >= NM) k = k - NM;
                if (!found && req[k]) begin
                    rr_pick = k[MIW-1:0];
                    found   = 1'b1;
                end
            end
        end
    endfunction

    // -------------------------------------------------------------------------
    // cross-block nets. Request/grant matrices are indexed [s*NM + m].
    // -------------------------------------------------------------------------
    wire [NS*NM-1:0] aw_req, ar_req, w_req;
    wire [NS*NM-1:0] aw_gnt, ar_gnt, w_gnt;
    wire [NM*SW-1:0] wr_tgt_w, rd_tgt_w;
    wire [NM-1:0]    wr_busy_w, rd_busy_w;     // outstanding count != 0
    wire [NM-1:0]    perr_m;                   // protection errors, master ports
    wire [NS-1:0]    perr_s;                   // protection errors, slave ports

    // =========================================================================
    // per-master side
    // =========================================================================
    genvar m, s;
    generate
        for (m = 0; m < NM; m = m + 1) begin : g_mst
            // ---------------- unpack ----------------
            wire [AW-1:0]  awaddr  = s_axi_awaddr[m*AW +: AW];
            wire [AW-1:0]  araddr  = s_axi_araddr[m*AW +: AW];
            wire           awvalid = s_axi_awvalid[m];
            wire           arvalid = s_axi_arvalid[m];
            wire           wvalid  = s_axi_wvalid[m];

            wire [NS-1:0]  conn    = CONN[m*NS +: NS];
            wire [SW-1:0]  aw_tgt  = decode(awaddr, conn);
            wire [SW-1:0]  ar_tgt  = decode(araddr, conn);

            reg  [SW-1:0]  wr_tgt, rd_tgt;
            reg  [CW-1:0]  wr_cnt, rd_cnt;
            wire           wr_busy = (wr_cnt != {CW{1'b0}});
            wire           rd_busy = (rd_cnt != {CW{1'b0}});

            assign wr_tgt_w[m*SW +: SW] = wr_tgt;
            assign rd_tgt_w[m*SW +: SW] = rd_tgt;
            assign wr_busy_w[m]         = wr_busy;
            assign rd_busy_w[m]         = rd_busy;

            wire aw_allow = !wr_busy ||
                            ((wr_tgt == aw_tgt) && (wr_cnt != MAXO[CW-1:0]));
            wire ar_allow = !rd_busy ||
                            ((rd_tgt == ar_tgt) && (rd_cnt != MAXO[CW-1:0]));

            // W follows the outstanding write target, or the AW being presented
            wire [SW-1:0]  w_tgt   = wr_busy ? wr_tgt : aw_tgt;
            wire           w_ok    = wvalid && (wr_busy || awvalid);

            wire [NS-1:0]  awg, arg, wg;
            for (s = 0; s < NS; s = s + 1) begin : g_req
                assign aw_req[s*NM+m] = awvalid && aw_allow && (aw_tgt == s);
                assign ar_req[s*NM+m] = arvalid && ar_allow && (ar_tgt == s);
                assign w_req [s*NM+m] = w_ok && (w_tgt == s);
                assign awg[s] = aw_gnt[s*NM+m];
                assign arg[s] = ar_gnt[s*NM+m];
                assign wg[s]  = w_gnt [s*NM+m];
            end

            // ---------------- DECERR slave ----------------
            wire dec_aw_req = awvalid && aw_allow && (aw_tgt == NS[SW-1:0]);
            wire dec_ar_req = arvalid && ar_allow && (ar_tgt == NS[SW-1:0]);
            wire dec_w_req  = w_ok && (w_tgt == NS[SW-1:0]);
            wire           dec_awready, dec_wready, dec_arready;
            wire           dec_bvalid, dec_rvalid, dec_rlast;
            wire [IDW-1:0] dec_bid, dec_rid;
            wire           dec_bready = s_axi_bready[m] && wr_busy && (wr_tgt == NS[SW-1:0]);
            wire           dec_rready = s_axi_rready[m] && rd_busy && (rd_tgt == NS[SW-1:0]);

            axi_xbar_decerr #(.IDW(IDW)) u_decerr (
                .clk       (clk),
                .rst_n     (rst_n),
                .aw_req    (dec_aw_req),
                .awid      (s_axi_awid[m*IDW +: IDW]),
                .awready   (dec_awready),
                .w_req     (dec_w_req),
                .wlast     (s_axi_wlast[m]),
                .wready    (dec_wready),
                .bid       (dec_bid),
                .bvalid    (dec_bvalid),
                .bready    (dec_bready),
                .ar_req    (dec_ar_req),
                .arid      (s_axi_arid[m*IDW +: IDW]),
                .arlen     (s_axi_arlen[m*8 +: 8]),
                .arready   (dec_arready),
                .rid       (dec_rid),
                .rlast     (dec_rlast),
                .rvalid    (dec_rvalid),
                .rready    (dec_rready)
            );

            // ---------------- ready back to master ----------------
            assign s_axi_awready[m] = (|awg) || (dec_aw_req && dec_awready);
            assign s_axi_arready[m] = (|arg) || (dec_ar_req && dec_arready);
            assign s_axi_wready[m]  = (|wg)  || (dec_w_req  && dec_wready);

            // ---------------- B response ----------------
            wire           wr_dec  = (wr_tgt == NS[SW-1:0]);
            wire           sb_vld  = m_axi_bvalid[wr_tgt] &&
                                     (m_axi_bid[wr_tgt*SIDW + IDW +: MIW] == m);
            assign s_axi_bvalid[m]          = wr_busy && (wr_dec ? dec_bvalid : sb_vld);
            assign s_axi_bid[m*IDW +: IDW]  = wr_dec ? dec_bid : m_axi_bid[wr_tgt*SIDW +: IDW];
            assign s_axi_bresp[m*2 +: 2]    = wr_dec ? 2'b11   : m_axi_bresp[wr_tgt*2 +: 2];

            // ---------------- R response ----------------
            wire           rd_dec  = (rd_tgt == NS[SW-1:0]);
            wire           sr_vld  = m_axi_rvalid[rd_tgt] &&
                                     (m_axi_rid[rd_tgt*SIDW + IDW +: MIW] == m);
            assign s_axi_rvalid[m]          = rd_busy && (rd_dec ? dec_rvalid : sr_vld);
            assign s_axi_rid[m*IDW +: IDW]  = rd_dec ? dec_rid : m_axi_rid[rd_tgt*SIDW +: IDW];
            assign s_axi_rdata[m*DW +: DW]  = rd_dec ? {DW{1'b0}} : m_axi_rdata[rd_tgt*DW +: DW];
            assign s_axi_rresp[m*2 +: 2]    = rd_dec ? 2'b11 : m_axi_rresp[rd_tgt*2 +: 2];
            assign s_axi_rlast[m]           = rd_dec ? dec_rlast : m_axi_rlast[rd_tgt];

            // ---------------- outstanding tracking ----------------
            wire aw_hs = awvalid && s_axi_awready[m];
            wire ar_hs = arvalid && s_axi_arready[m];
            wire b_hs  = s_axi_bvalid[m] && s_axi_bready[m];
            wire r_hs  = s_axi_rvalid[m] && s_axi_rready[m] && s_axi_rlast[m];

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    wr_tgt <= {SW{1'b0}};
                    rd_tgt <= {SW{1'b0}};
                    wr_cnt <= {CW{1'b0}};
                    rd_cnt <= {CW{1'b0}};
                end else begin
                    if (aw_hs) wr_tgt <= aw_tgt;
                    if (ar_hs) rd_tgt <= ar_tgt;
                    case ({aw_hs, b_hs})
                        2'b10:   wr_cnt <= wr_cnt + 1'b1;
                        2'b01:   wr_cnt <= wr_cnt - 1'b1;
                        default: wr_cnt <= wr_cnt;
                    endcase
                    case ({ar_hs, r_hs})
                        2'b10:   rd_cnt <= rd_cnt + 1'b1;
                        2'b01:   rd_cnt <= rd_cnt - 1'b1;
                        default: rd_cnt <= rd_cnt;
                    endcase
                end
            end

            // ---------------- interface protection (master port) ----------------
            if (PARITY > 0) begin : g_par
                // request checks: recompute and compare (HSR-BUS-01, HSR-BUS-03)
                wire [AXCK-1:0] aw_exp, ar_exp;
                wire [WCK-1:0]  w_exp;
                axi_par_ax #(.AW(AW), .IDW(IDW)) u_aw (
                    .id(s_axi_awid[m*IDW +: IDW]), .addr(awaddr), .len(s_axi_awlen[m*8 +: 8]),
                    .size(s_axi_awsize[m*3 +: 3]), .burst(s_axi_awburst[m*2 +: 2]),
                    .lock(s_axi_awlock[m]), .cache(s_axi_awcache[m*4 +: 4]),
                    .prot(s_axi_awprot[m*3 +: 3]), .chk(aw_exp));
                axi_par_ax #(.AW(AW), .IDW(IDW)) u_ar (
                    .id(s_axi_arid[m*IDW +: IDW]), .addr(araddr), .len(s_axi_arlen[m*8 +: 8]),
                    .size(s_axi_arsize[m*3 +: 3]), .burst(s_axi_arburst[m*2 +: 2]),
                    .lock(s_axi_arlock[m]), .cache(s_axi_arcache[m*4 +: 4]),
                    .prot(s_axi_arprot[m*3 +: 3]), .chk(ar_exp));
                axi_par_w #(.DW(DW)) u_w (
                    .data(s_axi_wdata[m*DW +: DW]), .strb(s_axi_wstrb[m*SBW +: SBW]),
                    .last(s_axi_wlast[m]), .chk(w_exp));
                wire inj = par_inj_i[0];
                wire e_aw = awvalid && ((aw_exp ^ {{(AXCK-1){1'b0}}, inj}) != s_axi_awchk[m*AXCK +: AXCK]);
                wire e_ar = arvalid && ((ar_exp ^ {{(AXCK-1){1'b0}}, inj}) != s_axi_archk[m*AXCK +: AXCK]);
                wire e_w  = wvalid  && ((w_exp  ^ {{(WCK-1){1'b0}},  inj}) != s_axi_wchk [m*WCK  +: WCK]);

                // response check bits to the master (HSR-BUS-04): forwarded from
                // the slave, master-index bits removed from the ID parity; the
                // DECERR slave is a source, so its check bits are generated here
                wire [SBCK-1:0] sb_chk = m_axi_bchk[wr_tgt*SBCK +: SBCK];
                wire [SRCK-1:0] sr_chk = m_axi_rchk[rd_tgt*SRCK +: SRCK];
                wire [IDC-1:0]  b_idc, r_idc;
                genvar k;
                for (k = 0; k < IDC; k = k + 1) begin : g_idc
                    assign b_idc[k] = sb_chk[k]          ^ idxp(m, k);
                    assign r_idc[k] = sr_chk[DW/8 + k]   ^ idxp(m, k);
                end
                wire [BCK-1:0] dec_bchk;
                wire [RCK-1:0] dec_rchk;
                axi_par_b #(.IDW(IDW)) u_db (.id(dec_bid), .resp(2'b11), .chk(dec_bchk));
                axi_par_r #(.DW(DW), .IDW(IDW)) u_dr (.id(dec_rid), .data({DW{1'b0}}),
                    .resp(2'b11), .last(dec_rlast), .chk(dec_rchk));
                assign s_axi_bchk[m*BCK +: BCK] = wr_dec ? dec_bchk : {sb_chk[SIDC], b_idc};
                assign s_axi_rchk[m*RCK +: RCK] = rd_dec ? dec_rchk :
                                                  {sr_chk[DW/8 + SIDC], r_idc, sr_chk[DW/8-1:0]};

                // handshake checks and monitors (HSR-BUS-05)
                wire e_hs;
                if (PARITY > 1) begin : g_hs
                    wire [4:0] hin = {s_axi_rready[m], s_axi_bready[m], arvalid, wvalid, awvalid};
                    assign s_axi_hchk_out[m*5 +: 5] = ~{s_axi_rvalid[m], s_axi_bvalid[m],
                                                        s_axi_arready[m], s_axi_wready[m],
                                                        s_axi_awready[m]};
                    // VALID must stay high until READY
                    reg aw_p, w_p, ar_p;
                    always @(posedge clk or negedge rst_n) begin
                        if (!rst_n) begin
                            aw_p <= 1'b0; w_p <= 1'b0; ar_p <= 1'b0;
                        end else begin
                            aw_p <= awvalid && !s_axi_awready[m];
                            w_p  <= wvalid  && !s_axi_wready[m];
                            ar_p <= arvalid && !s_axi_arready[m];
                        end
                    end
                    assign e_hs = (s_axi_hchk_in[m*5 +: 5] != ~hin) ||
                                  (aw_p && !awvalid) || (w_p && !wvalid) || (ar_p && !arvalid);
                end else begin : g_nohs
                    assign s_axi_hchk_out[m*5 +: 5] = 5'b0;
                    assign e_hs = 1'b0;
                end
                assign perr_m[m] = e_aw || e_ar || e_w || e_hs;
            end else begin : g_nopar
                assign s_axi_bchk[m*BCK +: BCK]  = {BCK{1'b0}};
                assign s_axi_rchk[m*RCK +: RCK]  = {RCK{1'b0}};
                assign s_axi_hchk_out[m*5 +: 5]  = 5'b0;
                assign perr_m[m] = 1'b0;
            end
        end
    endgenerate

    // =========================================================================
    // per-slave side
    // =========================================================================
    generate
        for (s = 0; s < NS; s = s + 1) begin : g_slv
            // ---------------------------------------------------------------
            // AR channel: round-robin, grant locked while VALID && !READY
            // ---------------------------------------------------------------
            wire [NM-1:0]  ar_r = ar_req[s*NM +: NM];
            reg            ar_lock;
            reg  [MIW-1:0] ar_lidx, ar_ptr;
            wire [MIW-1:0] ar_g = ar_lock ? ar_lidx : rr_pick(ar_r, ar_ptr);
            wire           ar_v = ar_r[ar_g];
            wire           ar_hs = ar_v && m_axi_arready[s];

            assign m_axi_arvalid[s]                = ar_v;
            assign m_axi_arid   [s*SIDW +: SIDW]   = {ar_g, s_axi_arid[ar_g*IDW +: IDW]};
            assign m_axi_araddr [s*AW +: AW]       = s_axi_araddr [ar_g*AW +: AW];
            assign m_axi_arlen  [s*8 +: 8]         = s_axi_arlen  [ar_g*8 +: 8];
            assign m_axi_arsize [s*3 +: 3]         = s_axi_arsize [ar_g*3 +: 3];
            assign m_axi_arburst[s*2 +: 2]         = s_axi_arburst[ar_g*2 +: 2];
            assign m_axi_arlock [s]                = s_axi_arlock [ar_g];
            assign m_axi_arcache[s*4 +: 4]         = s_axi_arcache[ar_g*4 +: 4];
            assign m_axi_arprot [s*3 +: 3]         = s_axi_arprot [ar_g*3 +: 3];

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    ar_lock <= 1'b0;
                    ar_lidx <= {MIW{1'b0}};
                    ar_ptr  <= {MIW{1'b0}};
                end else begin
                    ar_lock <= ar_v && !m_axi_arready[s];
                    ar_lidx <= ar_g;
                    if (ar_hs) ar_ptr <= ar_g;
                end
            end

            // ---------------------------------------------------------------
            // AW + W: write slot
            // ---------------------------------------------------------------
            wire [NM-1:0]  aw_r = aw_req[s*NM +: NM];
            wire           aw_any = |aw_r;
            reg            wslot, aw_done, w_done;
            reg  [MIW-1:0] w_idx, aw_ptr;
            wire [MIW-1:0] aw_g = wslot ? w_idx : rr_pick(aw_r, aw_ptr);
            wire           aw_v = wslot ? (!aw_done && aw_r[aw_g]) : aw_any;
            wire           w_open = wslot ? !w_done : aw_any;
            wire           w_v  = w_open && w_req[s*NM + aw_g];
            wire           aw_hs   = aw_v && m_axi_awready[s];
            wire           wl_hs   = w_v && m_axi_wready[s] && s_axi_wlast[aw_g];
            wire           aw_fin  = aw_done || aw_hs;
            wire           w_fin   = w_done  || wl_hs;

            assign m_axi_awvalid[s]                = aw_v;
            assign m_axi_awid   [s*SIDW +: SIDW]   = {aw_g, s_axi_awid[aw_g*IDW +: IDW]};
            assign m_axi_awaddr [s*AW +: AW]       = s_axi_awaddr [aw_g*AW +: AW];
            assign m_axi_awlen  [s*8 +: 8]         = s_axi_awlen  [aw_g*8 +: 8];
            assign m_axi_awsize [s*3 +: 3]         = s_axi_awsize [aw_g*3 +: 3];
            assign m_axi_awburst[s*2 +: 2]         = s_axi_awburst[aw_g*2 +: 2];
            assign m_axi_awlock [s]                = s_axi_awlock [aw_g];
            assign m_axi_awcache[s*4 +: 4]         = s_axi_awcache[aw_g*4 +: 4];
            assign m_axi_awprot [s*3 +: 3]         = s_axi_awprot [aw_g*3 +: 3];

            assign m_axi_wvalid [s]                = w_v;
            assign m_axi_wdata  [s*DW +: DW]       = s_axi_wdata[aw_g*DW +: DW];
            assign m_axi_wstrb  [s*SBW +: SBW]     = s_axi_wstrb[aw_g*SBW +: SBW];
            assign m_axi_wlast  [s]                = s_axi_wlast[aw_g];

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    wslot   <= 1'b0;
                    aw_done <= 1'b0;
                    w_done  <= 1'b0;
                    w_idx   <= {MIW{1'b0}};
                    aw_ptr  <= {MIW{1'b0}};
                end else if (wslot || aw_any) begin
                    if (aw_fin && w_fin) begin
                        wslot   <= 1'b0;
                        aw_done <= 1'b0;
                        w_done  <= 1'b0;
                        aw_ptr  <= aw_g;
                    end else begin
                        wslot   <= 1'b1;
                        aw_done <= aw_fin;
                        w_done  <= w_fin;
                        w_idx   <= aw_g;
                    end
                end
            end

            // ---------------------------------------------------------------
            // grants back to masters
            // ---------------------------------------------------------------
            genvar mm;
            for (mm = 0; mm < NM; mm = mm + 1) begin : g_gnt
                assign ar_gnt[s*NM+mm] = ar_hs && (ar_g == mm);
                assign aw_gnt[s*NM+mm] = aw_hs && (aw_g == mm);
                assign w_gnt [s*NM+mm] = w_v && m_axi_wready[s] && (aw_g == mm);
            end

            // ---------------------------------------------------------------
            // B / R ready: route by master index carried in the ID
            // ---------------------------------------------------------------
            wire [MIW-1:0] bm = m_axi_bid[s*SIDW + IDW +: MIW];
            wire [MIW-1:0] rm = m_axi_rid[s*SIDW + IDW +: MIW];
            assign m_axi_bready[s] = (bm < NM) && s_axi_bready[bm] && wr_busy_w[bm] &&
                                     (wr_tgt_w[bm*SW +: SW] == s);
            assign m_axi_rready[s] = (rm < NM) && s_axi_rready[rm] && rd_busy_w[rm] &&
                                     (rd_tgt_w[rm*SW +: SW] == s);

            // ---------------- interface protection (slave port) ----------------
            if (PARITY > 0) begin : g_par
                // request check bits forwarded from the granted master; the
                // master index prefixed to the ID is folded into the ID parity
                wire [AXCK-1:0] mc_aw = s_axi_awchk[aw_g*AXCK +: AXCK];
                wire [AXCK-1:0] mc_ar = s_axi_archk[ar_g*AXCK +: AXCK];
                wire [SIDC-1:0] aw_sid, ar_sid;
                genvar k;
                for (k = 0; k < SIDC; k = k + 1) begin : g_sid
                    if (k < IDC) begin : g_old
                        assign aw_sid[k] = mc_aw[AW/8 + k] ^ idxp(aw_g, k);
                        assign ar_sid[k] = mc_ar[AW/8 + k] ^ idxp(ar_g, k);
                    end else begin : g_new
                        assign aw_sid[k] = ~idxp(aw_g, k);
                        assign ar_sid[k] = ~idxp(ar_g, k);
                    end
                end
                assign m_axi_awchk[s*SXCK +: SXCK] = {mc_aw[AXCK-1 -: 3], aw_sid, mc_aw[AW/8-1:0]};
                assign m_axi_archk[s*SXCK +: SXCK] = {mc_ar[AXCK-1 -: 3], ar_sid, mc_ar[AW/8-1:0]};
                assign m_axi_wchk [s*WCK  +: WCK]  = s_axi_wchk[aw_g*WCK +: WCK];

                // response checks from the slave (HSR-BUS-04)
                wire [SBCK-1:0] b_exp;
                wire [SRCK-1:0] r_exp;
                axi_par_b #(.IDW(SIDW)) u_b (.id(m_axi_bid[s*SIDW +: SIDW]),
                    .resp(m_axi_bresp[s*2 +: 2]), .chk(b_exp));
                axi_par_r #(.DW(DW), .IDW(SIDW)) u_r (.id(m_axi_rid[s*SIDW +: SIDW]),
                    .data(m_axi_rdata[s*DW +: DW]), .resp(m_axi_rresp[s*2 +: 2]),
                    .last(m_axi_rlast[s]), .chk(r_exp));
                wire inj = par_inj_i[1];
                wire e_b = m_axi_bvalid[s] && ((b_exp ^ {{(SBCK-1){1'b0}}, inj}) != m_axi_bchk[s*SBCK +: SBCK]);
                wire e_r = m_axi_rvalid[s] && ((r_exp ^ {{(SRCK-1){1'b0}}, inj}) != m_axi_rchk[s*SRCK +: SRCK]);

                // handshake checks and monitors (HSR-BUS-05)
                wire e_hs;
                if (PARITY > 1) begin : g_hs
                    wire [4:0] hin = {m_axi_rvalid[s], m_axi_bvalid[s], m_axi_arready[s],
                                      m_axi_wready[s], m_axi_awready[s]};
                    assign m_axi_hchk_out[s*5 +: 5] = ~{m_axi_rready[s], m_axi_bready[s],
                                                        m_axi_arvalid[s], m_axi_wvalid[s],
                                                        m_axi_awvalid[s]};
                    reg b_p, r_p;
                    always @(posedge clk or negedge rst_n) begin
                        if (!rst_n) begin
                            b_p <= 1'b0; r_p <= 1'b0;
                        end else begin
                            b_p <= m_axi_bvalid[s] && !m_axi_bready[s];
                            r_p <= m_axi_rvalid[s] && !m_axi_rready[s];
                        end
                    end
                    // a response with no outstanding request from that master
                    wire b_orphan = m_axi_bvalid[s] && !((bm < NM) && wr_busy_w[bm] &&
                                                         (wr_tgt_w[bm*SW +: SW] == s));
                    wire r_orphan = m_axi_rvalid[s] && !((rm < NM) && rd_busy_w[rm] &&
                                                         (rd_tgt_w[rm*SW +: SW] == s));
                    assign e_hs = (m_axi_hchk_in[s*5 +: 5] != ~hin) ||
                                  (b_p && !m_axi_bvalid[s]) || (r_p && !m_axi_rvalid[s]) ||
                                  b_orphan || r_orphan;
                end else begin : g_nohs
                    assign m_axi_hchk_out[s*5 +: 5] = 5'b0;
                    assign e_hs = 1'b0;
                end
                assign perr_s[s] = e_b || e_r || e_hs;
            end else begin : g_nopar
                assign m_axi_awchk[s*SXCK +: SXCK] = {SXCK{1'b0}};
                assign m_axi_archk[s*SXCK +: SXCK] = {SXCK{1'b0}};
                assign m_axi_wchk [s*WCK  +: WCK]  = {WCK{1'b0}};
                assign m_axi_hchk_out[s*5 +: 5]    = 5'b0;
                assign perr_s[s] = 1'b0;
            end
        end
    endgenerate

    // -------------------------------------------------------------------------
    // error report (HSR-BUS-08: one register stage, error -> par_err_o in 1 clk)
    // -------------------------------------------------------------------------
    generate
        if (PARITY > 0) begin : g_err
            reg err_q;
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) err_q <= 1'b0;
                else        err_q <= (|perr_m) || (|perr_s);
            end
            assign par_err_o = err_q;
        end else begin : g_noerr
            assign par_err_o = 1'b0;
        end
    endgenerate

endmodule

`default_nettype wire
