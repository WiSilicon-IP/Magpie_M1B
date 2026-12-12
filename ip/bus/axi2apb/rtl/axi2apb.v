// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi2apb.v -- AXI4 slave to APB4 master bridge with PSEL decode
//              (Magpie_M1A v2 bus line, M3)
// -----------------------------------------------------------------------------
// AXI side : AXI4 slave, 32-bit data, INCR / WRAP / FIXED bursts (AxLEN<=255),
//            AxSIZE <= 2. AxLOCK/AxCACHE are not used (exclusive access is
//            answered with OKAY, which AXI allows).
// APB side : APB4 master (PPROT, PSTRB, PREADY, PSLVERR), NSLV select lines.
// Decode   : window BASE .. BASE + 2^WIN_BITS - 1, one 2^SLOT_BITS slot per
//            APB slave:  slot = ADDR[WIN_BITS-1:SLOT_BITS]
//            slot < NSLV -> PSEL[slot];  otherwise DECERR (no APB access).
//            Default: 0x1000_0000, 16 x 4 KB, 8 slaves (Magpie_M1A SoC v1)
//              0 UART 1 I2C 2 SPI 3 GPIO 4 TIMER 5 WDT 6 CAN 7 SYSCTL
// Bursts   : one APB transfer per AXI beat. An AXI burst never crosses 4 KB,
//            so it always stays in one slot.
// Response : write -> worst of all beats (DECERR > SLVERR > OKAY)
//            read  -> per beat (PSLVERR -> SLVERR)
// Ordering : one AXI transaction at a time; AW vs AR round-robin.
// Clocking : APB runs on the AXI clock. PCLKEN is the APB clock enable
//            (tie to 1'b1 for PCLK = ACLK). SETUP->ACCESS and the end of
//            ACCESS happen only on edges where PCLKEN = 1. Entry into SETUP
//            (PSEL rising, PADDR/PWRITE/PWDATA/PSTRB/PPROT updated) follows
//            the AXI handshake and may fall on a PCLKEN = 0 edge; seen from
//            the PCLKEN domain this is just a setup phase that started early.
//            APB slaves must qualify their transfer with the same PCLKEN
//            (PSEL & PENABLE & PREADY & PCLKEN) and count wait states only
//            on PCLKEN edges.
// PADDR    : word aligned ({ADDR[31:2], 2'b00}); byte lanes in PSTRB.
//            PSTRB = 0 for reads (APB4 rule).
// =============================================================================

`default_nettype none

module axi2apb #(
    parameter integer   IDW       = 5,
    parameter integer   AW        = 32,
    parameter integer   NSLV      = 8,
    parameter [AW-1:0]  BASE      = 32'h1000_0000,
    parameter integer   WIN_BITS  = 16,
    parameter integer   SLOT_BITS = 12,
    // interface protection (safety mechanism R11, layouts in axi_par_lib.v):
    //   PARITY     0 = off (default, identical to the unprotected bridge)
    //              1 = AXI payload parity + internal register parity
    //              2 = 1 + AXI VALID/READY inverted copies and handshake monitors
    //   APB_PARITY 0 = off (default); 1 = APB-side check bits (needs PARITY > 0)
    parameter integer   PARITY     = 0,
    parameter integer   APB_PARITY = 0,
    // derived -- do not override
    parameter integer   SLW       = (NSLV > 1) ? $clog2(NSLV) : 1,
    parameter integer   IDC       = (IDW + 7) / 8,
    parameter integer   AXCK      = AW / 8 + IDC + 3,
    parameter integer   WCK       = 32 / 8 + 1,
    parameter integer   BCK       = IDC + 1,
    parameter integer   RCK       = 32 / 8 + IDC + 1
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 pclken,

    // ---------------- AXI4 slave ----------------
    input  wire [IDW-1:0]       s_axi_awid,
    input  wire [AW-1:0]        s_axi_awaddr,
    input  wire [7:0]           s_axi_awlen,
    input  wire [2:0]           s_axi_awsize,
    input  wire [1:0]           s_axi_awburst,
    input  wire [2:0]           s_axi_awprot,
    input  wire                 s_axi_awvalid,
    output wire                 s_axi_awready,
    input  wire [31:0]          s_axi_wdata,
    input  wire [3:0]           s_axi_wstrb,
    input  wire                 s_axi_wlast,
    input  wire                 s_axi_wvalid,
    output wire                 s_axi_wready,
    output wire [IDW-1:0]       s_axi_bid,
    output wire [1:0]           s_axi_bresp,
    output wire                 s_axi_bvalid,
    input  wire                 s_axi_bready,
    input  wire [IDW-1:0]       s_axi_arid,
    input  wire [AW-1:0]        s_axi_araddr,
    input  wire [7:0]           s_axi_arlen,
    input  wire [2:0]           s_axi_arsize,
    input  wire [1:0]           s_axi_arburst,
    input  wire [2:0]           s_axi_arprot,
    input  wire                 s_axi_arvalid,
    output wire                 s_axi_arready,
    output wire [IDW-1:0]       s_axi_rid,
    output wire [31:0]          s_axi_rdata,
    output wire [1:0]           s_axi_rresp,
    output wire                 s_axi_rlast,
    output wire                 s_axi_rvalid,
    input  wire                 s_axi_rready,

    // ---------------- APB4 master ----------------
    output wire [AW-1:0]        paddr,
    output wire [NSLV-1:0]      psel,
    output wire                 penable,
    output wire                 pwrite,
    output wire [31:0]          pwdata,
    output wire [3:0]           pstrb,
    output wire [2:0]           pprot,
    input  wire [NSLV*32-1:0]   prdata,
    input  wire [NSLV-1:0]      pready,
    input  wire [NSLV-1:0]      pslverr,

    // ---------------- interface protection (PARITY > 0) ----------------
    // AxLOCK / AxCACHE are only used to verify the AxCHK control groups
    input  wire                 s_axi_awlock,
    input  wire [3:0]           s_axi_awcache,
    input  wire                 s_axi_arlock,
    input  wire [3:0]           s_axi_arcache,
    input  wire [AXCK-1:0]      s_axi_awchk,
    input  wire [WCK-1:0]       s_axi_wchk,
    output wire [BCK-1:0]       s_axi_bchk,
    input  wire [AXCK-1:0]      s_axi_archk,
    output wire [RCK-1:0]       s_axi_rchk,
    // PARITY = 2: ~{rready, bready, arvalid, wvalid, awvalid} in,
    //             ~{rvalid, bvalid, arready, wready, awready} out
    input  wire [4:0]           s_axi_hchk_in,
    output wire [4:0]           s_axi_hchk_out,
    // APB side (APB_PARITY = 1): odd parity per byte
    output wire [AW/8-1:0]      paddr_chk,
    output wire                 pctrl_chk,       // ~^{penable, pwrite, pprot}
    output wire [3:0]           pwdata_chk,
    output wire                 pstrb_chk,       // ~^pstrb
    input  wire [NSLV*4-1:0]    prdata_chk,      // completer i at [i*4 +: 4]
    input  wire [NSLV-1:0]      presp_chk,       // ~^{pslverr[i], pready[i]}
    // self-test injection: [0] AXI request checks, [1] internal + APB checks
    input  wire [1:0]           par_inj_i,
    output wire                 par_err_o        // registered error pulse
);

    localparam [1:0] RESP_OKAY = 2'b00, RESP_SLVERR = 2'b10, RESP_DECERR = 2'b11;
    localparam [1:0] BURST_FIXED = 2'b00, BURST_INCR = 2'b01, BURST_WRAP = 2'b10;

    localparam [2:0] ST_IDLE   = 3'd0,
                     ST_WDATA  = 3'd1,   // wait for the W beat of this APB write
                     ST_SETUP  = 3'd2,   // APB setup phase
                     ST_ACCESS = 3'd3,   // APB access phase (wait PREADY)
                     ST_RRESP  = 3'd4,   // present R beat
                     ST_BRESP  = 3'd5,   // present B
                     ST_WDRAIN = 3'd6,   // DECERR write: swallow W beats
                     ST_RDERR  = 3'd7;   // DECERR read: return error beats

    reg  [2:0]     state;
    reg            is_wr;
    reg            last_wr;              // round-robin memory
    reg  [IDW-1:0] id_q;
    reg  [AW-1:0]  addr_q;
    reg  [7:0]     len_q, beat_q;
    reg  [2:0]     size_q;
    reg  [1:0]     burst_q;
    reg  [2:0]     prot_q;
    reg  [SLW-1:0] sel_q;
    reg  [31:0]    wdata_q, rdata_q;
    reg  [3:0]     wstrb_q;
    reg  [1:0]     resp_q;               // R: this beat; B: accumulated

    // ---------------- request selection ----------------
    wire pick_wr = s_axi_awvalid && (!s_axi_arvalid || !last_wr);
    wire pick_rd = s_axi_arvalid && !pick_wr;
    wire idle    = (state == ST_IDLE);

    assign s_axi_awready = idle && pick_wr;
    assign s_axi_arready = idle && pick_rd;

    wire [AW-1:0] hdr_addr = pick_wr ? s_axi_awaddr : s_axi_araddr;
    wire          in_win   = (hdr_addr[AW-1:WIN_BITS] == BASE[AW-1:WIN_BITS]);
    wire [WIN_BITS-SLOT_BITS-1:0] hdr_slot = hdr_addr[WIN_BITS-1:SLOT_BITS];
    wire          hdr_ok   = in_win && (hdr_slot < NSLV);

    // ---------------- next beat address (AXI burst rules) ----------------
    // Only the low 12 bits change (a burst never crosses 4 KB).
    wire [11:0] incr      = 12'd1 << size_q;
    wire [11:0] lo        = addr_q[11:0];
    wire [11:0] lo_align  = lo & ~(incr - 12'd1);
    wire [11:0] lo_inc    = lo_align + incr;
    wire [11:0] wrap_len  = incr * ({4'd0, len_q} + 12'd1);
    wire [11:0] wrap_mask = wrap_len - 12'd1;
    wire [11:0] lo_wrap   = (lo & ~wrap_mask) | (lo_inc & wrap_mask);
    wire [11:0] lo_next   = (burst_q == BURST_FIXED) ? lo :
                            (burst_q == BURST_WRAP)  ? lo_wrap : lo_inc;
    wire [AW-1:0] addr_next = {addr_q[AW-1:12], lo_next};

    wire last_beat = (beat_q == len_q);

    // ---------------- selected APB slave ----------------
    wire        sel_ready  = pready[sel_q];
    wire        sel_err    = pslverr[sel_q];
    wire [31:0] sel_rdata  = prdata[sel_q*32 +: 32];
    wire        apb_done   = (state == ST_ACCESS) && pclken && sel_ready;

    // ---------------- FSM ----------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state   <= ST_IDLE;
            is_wr   <= 1'b0;
            last_wr <= 1'b0;
            id_q    <= {IDW{1'b0}};
            addr_q  <= {AW{1'b0}};
            len_q   <= 8'd0;
            beat_q  <= 8'd0;
            size_q  <= 3'd0;
            burst_q <= 2'b00;
            prot_q  <= 3'd0;
            sel_q   <= {SLW{1'b0}};
            wdata_q <= 32'd0;
            wstrb_q <= 4'd0;
            rdata_q <= 32'd0;
            resp_q  <= RESP_OKAY;
        end else begin
            case (state)
            ST_IDLE: begin
                if (pick_wr || pick_rd) begin
                    is_wr   <= pick_wr;
                    last_wr <= pick_wr;
                    id_q    <= pick_wr ? s_axi_awid    : s_axi_arid;
                    addr_q  <= hdr_addr;
                    len_q   <= pick_wr ? s_axi_awlen   : s_axi_arlen;
                    size_q  <= pick_wr ? s_axi_awsize  : s_axi_arsize;
                    burst_q <= pick_wr ? s_axi_awburst : s_axi_arburst;
                    prot_q  <= pick_wr ? s_axi_awprot  : s_axi_arprot;
                    sel_q   <= hdr_slot[SLW-1:0];
                    beat_q  <= 8'd0;
                    rdata_q <= 32'd0;
                    resp_q  <= hdr_ok ? RESP_OKAY : RESP_DECERR;
                    if (pick_wr) state <= hdr_ok ? ST_WDATA : ST_WDRAIN;
                    else         state <= hdr_ok ? ST_SETUP : ST_RDERR;
                end
            end

            ST_WDATA: begin
                if (s_axi_wvalid) begin
                    wdata_q <= s_axi_wdata;
                    wstrb_q <= s_axi_wstrb;
                    state   <= ST_SETUP;
                end
            end

            ST_SETUP: begin
                if (pclken) state <= ST_ACCESS;
            end

            ST_ACCESS: begin
                if (apb_done) begin
                    if (is_wr) begin
                        if (sel_err) resp_q <= RESP_SLVERR;
                        if (last_beat) begin
                            state <= ST_BRESP;
                        end else begin
                            addr_q <= addr_next;
                            beat_q <= beat_q + 8'd1;
                            state  <= ST_WDATA;
                        end
                    end else begin
                        rdata_q <= sel_rdata;
                        resp_q  <= sel_err ? RESP_SLVERR : RESP_OKAY;
                        state   <= ST_RRESP;
                    end
                end
            end

            ST_RRESP: begin
                if (s_axi_rready) begin
                    if (last_beat) begin
                        state <= ST_IDLE;
                    end else begin
                        addr_q <= addr_next;
                        beat_q <= beat_q + 8'd1;
                        state  <= ST_SETUP;
                    end
                end
            end

            ST_BRESP: begin
                if (s_axi_bready) state <= ST_IDLE;
            end

            ST_WDRAIN: begin
                if (s_axi_wvalid) begin
                    if (last_beat) state  <= ST_BRESP;
                    else           beat_q <= beat_q + 8'd1;
                end
            end

            ST_RDERR: begin
                if (s_axi_rready) begin
                    if (last_beat) state  <= ST_IDLE;
                    else           beat_q <= beat_q + 8'd1;
                end
            end

            default: state <= ST_IDLE;
            endcase
        end
    end

    // ---------------- AXI outputs ----------------
    assign s_axi_wready = (state == ST_WDATA) || (state == ST_WDRAIN);
    assign s_axi_bvalid = (state == ST_BRESP);
    assign s_axi_bid    = id_q;
    assign s_axi_bresp  = resp_q;
    assign s_axi_rvalid = (state == ST_RRESP) || (state == ST_RDERR);
    assign s_axi_rid    = id_q;
    assign s_axi_rdata  = rdata_q;
    assign s_axi_rresp  = (state == ST_RDERR) ? RESP_DECERR : resp_q;
    assign s_axi_rlast  = last_beat;

    // s_axi_wlast is intentionally unused: the beat count comes from AWLEN.
    // An AXI protocol checker flags WLAST mismatches.

    // ---------------- APB outputs ----------------
    wire apb_act = (state == ST_SETUP) || (state == ST_ACCESS);

    genvar i;
    generate
        for (i = 0; i < NSLV; i = i + 1) begin : g_psel
            assign psel[i] = apb_act && (sel_q == i);
        end
    endgenerate

    assign penable = (state == ST_ACCESS);
    assign paddr   = {addr_q[AW-1:2], 2'b00};
    assign pwrite  = is_wr;
    assign pwdata  = wdata_q;
    assign pstrb   = is_wr ? wstrb_q : 4'b0000;
    assign pprot   = prot_q;

    // =========================================================================
    // interface protection (R11)
    // =========================================================================
    generate
        if (PARITY > 0) begin : g_par
            // ---------------- AXI request checks (HSR-BUS-01, HSR-BUS-03) ----------------
            wire [AXCK-1:0] aw_exp, ar_exp;
            wire [WCK-1:0]  w_exp;
            axi_par_ax #(.AW(AW), .IDW(IDW)) u_aw (.id(s_axi_awid), .addr(s_axi_awaddr),
                .len(s_axi_awlen), .size(s_axi_awsize), .burst(s_axi_awburst),
                .lock(s_axi_awlock), .cache(s_axi_awcache), .prot(s_axi_awprot), .chk(aw_exp));
            axi_par_ax #(.AW(AW), .IDW(IDW)) u_ar (.id(s_axi_arid), .addr(s_axi_araddr),
                .len(s_axi_arlen), .size(s_axi_arsize), .burst(s_axi_arburst),
                .lock(s_axi_arlock), .cache(s_axi_arcache), .prot(s_axi_arprot), .chk(ar_exp));
            axi_par_w #(.DW(32)) u_w (.data(s_axi_wdata), .strb(s_axi_wstrb),
                .last(s_axi_wlast), .chk(w_exp));
            wire inj0 = par_inj_i[0];
            wire inj1 = par_inj_i[1];
            wire e_aw = s_axi_awvalid && ((aw_exp ^ {{(AXCK-1){1'b0}}, inj0}) != s_axi_awchk);
            wire e_ar = s_axi_arvalid && ((ar_exp ^ {{(AXCK-1){1'b0}}, inj0}) != s_axi_archk);
            wire e_w  = s_axi_wvalid  && ((w_exp  ^ {{(WCK-1){1'b0}},  inj0}) != s_axi_wchk);

            // ---------------- internal register parity (HSR-BUS-06) ----------------
            // Address, ID and data parity are taken from the incoming check
            // bits (not recomputed), so a corrupted capture is also detected.
            // Every protected register is checked continuously; parity
            // registers reset to the parity of zero.
            wire [AXCK-1:0] hdr_chk = pick_wr ? s_axi_awchk : s_axi_archk;
            wire [AW/8-1:0] an_chk;                     // parity of addr_next
            axi_par_odd #(.W(AW)) u_an (.d(addr_next), .p(an_chk));
            wire [3:0]      rd_chk_gen;
            axi_par_odd #(.W(32)) u_rg (.d(sel_rdata), .p(rd_chk_gen));
            wire [3:0]      sel_rchk = (APB_PARITY > 0) ? prdata_chk[sel_q*4 +: 4] : rd_chk_gen;

            reg [AW/8-1:0] addr_p;
            reg [IDC-1:0]  id_p;
            reg            len_p, cfg_p, strb_p, resp_p;
            reg [3:0]      wdata_p, rdata_p;
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    addr_p  <= {(AW/8){1'b1}};
                    id_p    <= {IDC{1'b1}};
                    len_p   <= 1'b1;
                    cfg_p   <= 1'b1;
                    strb_p  <= 1'b1;
                    resp_p  <= 1'b1;
                    wdata_p <= 4'hF;
                    rdata_p <= 4'hF;
                end else begin
                    case (state)
                    ST_IDLE: if (pick_wr || pick_rd) begin
                        addr_p  <= hdr_chk[AW/8-1:0];
                        id_p    <= hdr_chk[AW/8 +: IDC];
                        len_p   <= hdr_chk[AW/8 + IDC];
                        cfg_p   <= pick_wr ? ~^{s_axi_awsize, s_axi_awburst, s_axi_awprot}
                                           : ~^{s_axi_arsize, s_axi_arburst, s_axi_arprot};
                        rdata_p <= 4'hF;
                        resp_p  <= hdr_ok ? ~^RESP_OKAY : ~^RESP_DECERR;
                    end
                    ST_WDATA: if (s_axi_wvalid) begin
                        wdata_p <= s_axi_wchk[3:0];
                        strb_p  <= ~^s_axi_wstrb;
                    end
                    ST_ACCESS: if (apb_done) begin
                        if (is_wr) begin
                            if (sel_err) resp_p <= ~^RESP_SLVERR;
                            if (!last_beat) addr_p <= an_chk;
                        end else begin
                            rdata_p <= sel_rchk;
                            resp_p  <= sel_err ? ~^RESP_SLVERR : ~^RESP_OKAY;
                        end
                    end
                    ST_RRESP: if (s_axi_rready && !last_beat) addr_p <= an_chk;
                    default: ;
                    endcase
                end
            end

            wire [AW/8-1:0] addr_g;
            wire [IDC-1:0]  id_g;
            wire [3:0]      wdata_g, rdata_g;
            axi_par_odd #(.W(AW))  u_ag (.d(addr_q),  .p(addr_g));
            axi_par_odd #(.W(IDW)) u_ig (.d(id_q),    .p(id_g));
            axi_par_odd #(.W(32))  u_wg (.d(wdata_q), .p(wdata_g));
            axi_par_odd #(.W(32))  u_dg (.d(rdata_q), .p(rdata_g));
            wire e_reg = ({addr_g, id_g, ~^len_q, ~^{size_q, burst_q, prot_q}, ~^wstrb_q,
                           ~^resp_q, wdata_g, rdata_g} ^ {{(AW/8+IDC+11){1'b0}}, inj1}) !=
                         {addr_p, id_p, len_p, cfg_p, strb_p, resp_p, wdata_p, rdata_p};

            // ---------------- AXI response check bits (HSR-BUS-04) ----------------
            wire rd_err_st = (state == ST_RDERR);
            assign s_axi_bchk = {resp_p, id_p};
            assign s_axi_rchk = {~^{s_axi_rlast, s_axi_rresp}, id_p,
                                 rd_err_st ? 4'hF : rdata_p};

            // ---------------- handshake (HSR-BUS-05) ----------------
            wire e_hs;
            if (PARITY > 1) begin : g_hs
                assign s_axi_hchk_out = ~{s_axi_rvalid, s_axi_bvalid, s_axi_arready,
                                          s_axi_wready, s_axi_awready};
                reg aw_pend, w_pend, ar_pend;
                always @(posedge clk or negedge rst_n) begin
                    if (!rst_n) begin
                        aw_pend <= 1'b0; w_pend <= 1'b0; ar_pend <= 1'b0;
                    end else begin
                        aw_pend <= s_axi_awvalid && !s_axi_awready;
                        w_pend  <= s_axi_wvalid  && !s_axi_wready;
                        ar_pend <= s_axi_arvalid && !s_axi_arready;
                    end
                end
                assign e_hs = (s_axi_hchk_in != ~{s_axi_rready, s_axi_bready, s_axi_arvalid,
                                                  s_axi_wvalid, s_axi_awvalid}) ||
                              (aw_pend && !s_axi_awvalid) || (w_pend && !s_axi_wvalid) ||
                              (ar_pend && !s_axi_arvalid);
            end else begin : g_nohs
                assign s_axi_hchk_out = 5'b0;
                assign e_hs = 1'b0;
            end

            // ---------------- APB side (HSR-BUS-07) ----------------
            wire e_apb;
            if (APB_PARITY > 0) begin : g_apb
                assign paddr_chk  = addr_p ^ {{(AW/8-1){1'b0}}, addr_q[1] ^ addr_q[0]};
                assign pctrl_chk  = ~^{penable, pwrite, pprot};
                assign pwdata_chk = wdata_p;
                assign pstrb_chk  = is_wr ? strb_p : 1'b1;
                wire acc = (state == ST_ACCESS) && pclken;
                wire e_resp = acc && ((~^{sel_err, sel_ready} ^ inj1) != presp_chk[sel_q]);
                wire e_rdat = acc && sel_ready && !is_wr &&
                              ((rd_chk_gen ^ {3'b0, inj1}) != prdata_chk[sel_q*4 +: 4]);
                assign e_apb = e_resp || e_rdat;
            end else begin : g_noapb
                assign paddr_chk  = {(AW/8){1'b0}};
                assign pctrl_chk  = 1'b0;
                assign pwdata_chk = 4'b0;
                assign pstrb_chk  = 1'b0;
                assign e_apb      = 1'b0;
            end

            // ---------------- error report (HSR-BUS-08) ----------------
            reg err_q;
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) err_q <= 1'b0;
                else        err_q <= e_aw || e_ar || e_w || e_reg || e_hs || e_apb;
            end
            assign par_err_o = err_q;
        end else begin : g_nopar
            assign s_axi_bchk     = {BCK{1'b0}};
            assign s_axi_rchk     = {RCK{1'b0}};
            assign s_axi_hchk_out = 5'b0;
            assign paddr_chk      = {(AW/8){1'b0}};
            assign pctrl_chk      = 1'b0;
            assign pwdata_chk     = 4'b0;
            assign pstrb_chk      = 1'b0;
            assign par_err_o      = 1'b0;
        end
    endgenerate

endmodule

`default_nettype wire
