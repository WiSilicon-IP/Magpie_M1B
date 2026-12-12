// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// bus_sys_lint_top.v -- lint / trial-synthesis wrapper of the system bus:
//   2 AXI masters -> axi_xbar (NS=5) -> s0..s3 exported, s4 -> axi2apb (7 APB)
// Not a deliverable top; the SoC top is owned by the integration line.
// =============================================================================
`default_nettype none

module bus_sys_lint_top #(
    parameter integer NM = 2, NS = 5, IDW = 4, NSLV = 8,
    parameter integer SIDW = IDW + 1, NE = NS - 1,
    // Magpie_M1A: m0 = I-side (ROM + SRAM only), m1 = D-side
    parameter [NM*NS-1:0] CONN = {5'b11111, 5'b00011},
    parameter integer PARITY = 0,          // R11 interface protection (0/1/2)
    parameter integer IDC = (IDW + 7) / 8, SIDC = (SIDW + 7) / 8,
    parameter integer AXCK = 4 + IDC + 3, SXCK = 4 + SIDC + 3, WCK = 5,
    parameter integer BCK = IDC + 1, SBCK = SIDC + 1, RCK = 4 + IDC + 1, SRCK = 4 + SIDC + 1
) (
    // interface protection (unused when PARITY = 0)
    input  wire [NM*AXCK-1:0]   s_awchk,   input  wire [NM*AXCK-1:0] s_archk,
    input  wire [NM*WCK-1:0]    s_wchk,    output wire [NM*BCK-1:0]  s_bchk,
    output wire [NM*RCK-1:0]    s_rchk,
    input  wire [NM*5-1:0]      s_hchk_in, output wire [NM*5-1:0]    s_hchk_out,
    output wire [NE*SXCK-1:0]   m_awchk,   output wire [NE*SXCK-1:0] m_archk,
    output wire [NE*WCK-1:0]    m_wchk,    input  wire [NE*SBCK-1:0] m_bchk,
    input  wire [NE*SRCK-1:0]   m_rchk,
    output wire [NE*5-1:0]      m_hchk_out, input wire [NE*5-1:0]    m_hchk_in,
    output wire [3:0]           paddr_chk, output wire               pctrl_chk,
    output wire [3:0]           pwdata_chk, output wire              pstrb_chk,
    input  wire [NSLV*4-1:0]    prdata_chk, input wire [NSLV-1:0]    presp_chk,
    input  wire [3:0]           par_inj_i,  // [1:0] crossbar, [3:2] bridge
    output wire                 par_err_o,

    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 pclken,
    // masters
    input  wire [NM*IDW-1:0]    s_awid,    input  wire [NM*32-1:0] s_awaddr,
    input  wire [NM*8-1:0]      s_awlen,   input  wire [NM*3-1:0]  s_awsize,
    input  wire [NM*2-1:0]      s_awburst, input  wire [NM-1:0]    s_awlock,
    input  wire [NM*4-1:0]      s_awcache, input  wire [NM*3-1:0]  s_awprot,
    input  wire [NM-1:0]        s_awvalid, output wire [NM-1:0]    s_awready,
    input  wire [NM*32-1:0]     s_wdata,   input  wire [NM*4-1:0]  s_wstrb,
    input  wire [NM-1:0]        s_wlast,   input  wire [NM-1:0]    s_wvalid,
    output wire [NM-1:0]        s_wready,
    output wire [NM*IDW-1:0]    s_bid,     output wire [NM*2-1:0]  s_bresp,
    output wire [NM-1:0]        s_bvalid,  input  wire [NM-1:0]    s_bready,
    input  wire [NM*IDW-1:0]    s_arid,    input  wire [NM*32-1:0] s_araddr,
    input  wire [NM*8-1:0]      s_arlen,   input  wire [NM*3-1:0]  s_arsize,
    input  wire [NM*2-1:0]      s_arburst, input  wire [NM-1:0]    s_arlock,
    input  wire [NM*4-1:0]      s_arcache, input  wire [NM*3-1:0]  s_arprot,
    input  wire [NM-1:0]        s_arvalid, output wire [NM-1:0]    s_arready,
    output wire [NM*IDW-1:0]    s_rid,     output wire [NM*32-1:0] s_rdata,
    output wire [NM*2-1:0]      s_rresp,   output wire [NM-1:0]    s_rlast,
    output wire [NM-1:0]        s_rvalid,  input  wire [NM-1:0]    s_rready,
    // exported AXI slave ports s0..s3
    output wire [NE*SIDW-1:0]   m_awid,    output wire [NE*32-1:0] m_awaddr,
    output wire [NE*8-1:0]      m_awlen,   output wire [NE*3-1:0]  m_awsize,
    output wire [NE*2-1:0]      m_awburst, output wire [NE-1:0]    m_awlock,
    output wire [NE*4-1:0]      m_awcache, output wire [NE*3-1:0]  m_awprot,
    output wire [NE-1:0]        m_awvalid, input  wire [NE-1:0]    m_awready,
    output wire [NE*32-1:0]     m_wdata,   output wire [NE*4-1:0]  m_wstrb,
    output wire [NE-1:0]        m_wlast,   output wire [NE-1:0]    m_wvalid,
    input  wire [NE-1:0]        m_wready,
    input  wire [NE*SIDW-1:0]   m_bid,     input  wire [NE*2-1:0]  m_bresp,
    input  wire [NE-1:0]        m_bvalid,  output wire [NE-1:0]    m_bready,
    output wire [NE*SIDW-1:0]   m_arid,    output wire [NE*32-1:0] m_araddr,
    output wire [NE*8-1:0]      m_arlen,   output wire [NE*3-1:0]  m_arsize,
    output wire [NE*2-1:0]      m_arburst, output wire [NE-1:0]    m_arlock,
    output wire [NE*4-1:0]      m_arcache, output wire [NE*3-1:0]  m_arprot,
    output wire [NE-1:0]        m_arvalid, input  wire [NE-1:0]    m_arready,
    input  wire [NE*SIDW-1:0]   m_rid,     input  wire [NE*32-1:0] m_rdata,
    input  wire [NE*2-1:0]      m_rresp,   input  wire [NE-1:0]    m_rlast,
    input  wire [NE-1:0]        m_rvalid,  output wire [NE-1:0]    m_rready,
    // APB
    output wire [31:0]          paddr,     output wire [NSLV-1:0]  psel,
    output wire                 penable,   output wire             pwrite,
    output wire [31:0]          pwdata,    output wire [3:0]       pstrb,
    output wire [2:0]           pprot,     input  wire [NSLV*32-1:0] prdata,
    input  wire [NSLV-1:0]      pready,    input  wire [NSLV-1:0]  pslverr
);

    // full slave-side buses; slot NS-1 goes to the bridge
    wire [NS*SIDW-1:0] x_awid, x_bid, x_arid, x_rid;
    wire [NS*32-1:0]   x_awaddr, x_araddr, x_wdata, x_rdata;
    wire [NS*8-1:0]    x_awlen, x_arlen;
    wire [NS*3-1:0]    x_awsize, x_arsize, x_awprot, x_arprot;
    wire [NS*2-1:0]    x_awburst, x_arburst, x_bresp, x_rresp;
    wire [NS*4-1:0]    x_awcache, x_arcache, x_wstrb;
    wire [NS-1:0]      x_awlock, x_arlock, x_awvalid, x_awready, x_wlast, x_wvalid, x_wready;
    wire [NS-1:0]      x_bvalid, x_bready, x_arvalid, x_arready, x_rlast, x_rvalid, x_rready;

    // full slave-side check-bit buses; slot NS-1 goes to the bridge
    wire [NS*SXCK-1:0] x_awchk, x_archk;
    wire [NS*WCK-1:0]  x_wchk;
    wire [NS*SBCK-1:0] x_bchk;
    wire [NS*SRCK-1:0] x_rchk;
    wire [NS*5-1:0]    x_hchk_out, x_hchk_in;
    wire               xbar_err, br_err;
    assign par_err_o = xbar_err | br_err;
    assign m_awchk    = x_awchk[NE*SXCK-1:0];  assign m_archk = x_archk[NE*SXCK-1:0];
    assign m_wchk     = x_wchk[NE*WCK-1:0];    assign m_hchk_out = x_hchk_out[NE*5-1:0];
    assign x_bchk[NE*SBCK-1:0] = m_bchk;       assign x_rchk[NE*SRCK-1:0] = m_rchk;
    assign x_hchk_in[NE*5-1:0] = m_hchk_in;
    axi_xbar #(.NM(NM), .NS(NS), .IDW(IDW), .CONN(CONN), .PARITY(PARITY)) u_xbar (
        .s_axi_awchk(s_awchk), .s_axi_wchk(s_wchk), .s_axi_bchk(s_bchk), .s_axi_archk(s_archk),
        .s_axi_rchk(s_rchk), .s_axi_hchk_in(s_hchk_in), .s_axi_hchk_out(s_hchk_out),
        .m_axi_awchk(x_awchk), .m_axi_wchk(x_wchk), .m_axi_bchk(x_bchk), .m_axi_archk(x_archk),
        .m_axi_rchk(x_rchk), .m_axi_hchk_out(x_hchk_out), .m_axi_hchk_in(x_hchk_in),
        .par_inj_i(par_inj_i[1:0]), .par_err_o(xbar_err),
        .clk(clk), .rst_n(rst_n),
        .s_axi_awid(s_awid), .s_axi_awaddr(s_awaddr), .s_axi_awlen(s_awlen), .s_axi_awsize(s_awsize),
        .s_axi_awburst(s_awburst), .s_axi_awlock(s_awlock), .s_axi_awcache(s_awcache), .s_axi_awprot(s_awprot),
        .s_axi_awvalid(s_awvalid), .s_axi_awready(s_awready),
        .s_axi_wdata(s_wdata), .s_axi_wstrb(s_wstrb), .s_axi_wlast(s_wlast), .s_axi_wvalid(s_wvalid),
        .s_axi_wready(s_wready),
        .s_axi_bid(s_bid), .s_axi_bresp(s_bresp), .s_axi_bvalid(s_bvalid), .s_axi_bready(s_bready),
        .s_axi_arid(s_arid), .s_axi_araddr(s_araddr), .s_axi_arlen(s_arlen), .s_axi_arsize(s_arsize),
        .s_axi_arburst(s_arburst), .s_axi_arlock(s_arlock), .s_axi_arcache(s_arcache), .s_axi_arprot(s_arprot),
        .s_axi_arvalid(s_arvalid), .s_axi_arready(s_arready),
        .s_axi_rid(s_rid), .s_axi_rdata(s_rdata), .s_axi_rresp(s_rresp), .s_axi_rlast(s_rlast),
        .s_axi_rvalid(s_rvalid), .s_axi_rready(s_rready),
        .m_axi_awid(x_awid), .m_axi_awaddr(x_awaddr), .m_axi_awlen(x_awlen), .m_axi_awsize(x_awsize),
        .m_axi_awburst(x_awburst), .m_axi_awlock(x_awlock), .m_axi_awcache(x_awcache), .m_axi_awprot(x_awprot),
        .m_axi_awvalid(x_awvalid), .m_axi_awready(x_awready),
        .m_axi_wdata(x_wdata), .m_axi_wstrb(x_wstrb), .m_axi_wlast(x_wlast), .m_axi_wvalid(x_wvalid),
        .m_axi_wready(x_wready),
        .m_axi_bid(x_bid), .m_axi_bresp(x_bresp), .m_axi_bvalid(x_bvalid), .m_axi_bready(x_bready),
        .m_axi_arid(x_arid), .m_axi_araddr(x_araddr), .m_axi_arlen(x_arlen), .m_axi_arsize(x_arsize),
        .m_axi_arburst(x_arburst), .m_axi_arlock(x_arlock), .m_axi_arcache(x_arcache), .m_axi_arprot(x_arprot),
        .m_axi_arvalid(x_arvalid), .m_axi_arready(x_arready),
        .m_axi_rid(x_rid), .m_axi_rdata(x_rdata), .m_axi_rresp(x_rresp), .m_axi_rlast(x_rlast),
        .m_axi_rvalid(x_rvalid), .m_axi_rready(x_rready));

    // ---- s0..s3 exported ----
    assign m_awid    = x_awid   [NE*SIDW-1:0];  assign m_awaddr  = x_awaddr [NE*32-1:0];
    assign m_awlen   = x_awlen  [NE*8-1:0];     assign m_awsize  = x_awsize [NE*3-1:0];
    assign m_awburst = x_awburst[NE*2-1:0];     assign m_awlock  = x_awlock [NE-1:0];
    assign m_awcache = x_awcache[NE*4-1:0];     assign m_awprot  = x_awprot [NE*3-1:0];
    assign m_awvalid = x_awvalid[NE-1:0];       assign m_wdata   = x_wdata  [NE*32-1:0];
    assign m_wstrb   = x_wstrb  [NE*4-1:0];     assign m_wlast   = x_wlast  [NE-1:0];
    assign m_wvalid  = x_wvalid [NE-1:0];       assign m_bready  = x_bready [NE-1:0];
    assign m_arid    = x_arid   [NE*SIDW-1:0];  assign m_araddr  = x_araddr [NE*32-1:0];
    assign m_arlen   = x_arlen  [NE*8-1:0];     assign m_arsize  = x_arsize [NE*3-1:0];
    assign m_arburst = x_arburst[NE*2-1:0];     assign m_arlock  = x_arlock [NE-1:0];
    assign m_arcache = x_arcache[NE*4-1:0];     assign m_arprot  = x_arprot [NE*3-1:0];
    assign m_arvalid = x_arvalid[NE-1:0];       assign m_rready  = x_rready [NE-1:0];

    assign x_awready[NE-1:0]     = m_awready;   assign x_wready[NE-1:0]      = m_wready;
    assign x_bid[NE*SIDW-1:0]    = m_bid;       assign x_bresp[NE*2-1:0]     = m_bresp;
    assign x_bvalid[NE-1:0]      = m_bvalid;    assign x_arready[NE-1:0]     = m_arready;
    assign x_rid[NE*SIDW-1:0]    = m_rid;       assign x_rdata[NE*32-1:0]    = m_rdata;
    assign x_rresp[NE*2-1:0]     = m_rresp;     assign x_rlast[NE-1:0]       = m_rlast;
    assign x_rvalid[NE-1:0]      = m_rvalid;

    // ---- s4 -> bridge ----
    localparam integer A = NS - 1;
    // AxLOCK / AxCACHE of slot A only feed the bridge parity check (PARITY > 0)

    axi2apb #(.IDW(SIDW), .NSLV(NSLV), .PARITY(PARITY), .APB_PARITY(PARITY > 0)) u_bridge (
        .s_axi_awlock(x_awlock[A]), .s_axi_awcache(x_awcache[A*4 +: 4]),
        .s_axi_arlock(x_arlock[A]), .s_axi_arcache(x_arcache[A*4 +: 4]),
        .s_axi_awchk(x_awchk[A*SXCK +: SXCK]), .s_axi_wchk(x_wchk[A*WCK +: WCK]),
        .s_axi_bchk(x_bchk[A*SBCK +: SBCK]), .s_axi_archk(x_archk[A*SXCK +: SXCK]),
        .s_axi_rchk(x_rchk[A*SRCK +: SRCK]), .s_axi_hchk_in(x_hchk_out[A*5 +: 5]),
        .s_axi_hchk_out(x_hchk_in[A*5 +: 5]), .paddr_chk(paddr_chk), .pctrl_chk(pctrl_chk),
        .pwdata_chk(pwdata_chk), .pstrb_chk(pstrb_chk), .prdata_chk(prdata_chk),
        .presp_chk(presp_chk), .par_inj_i(par_inj_i[3:2]), .par_err_o(br_err),
        .clk(clk), .rst_n(rst_n), .pclken(pclken),
        .s_axi_awid(x_awid[A*SIDW +: SIDW]), .s_axi_awaddr(x_awaddr[A*32 +: 32]),
        .s_axi_awlen(x_awlen[A*8 +: 8]), .s_axi_awsize(x_awsize[A*3 +: 3]),
        .s_axi_awburst(x_awburst[A*2 +: 2]), .s_axi_awprot(x_awprot[A*3 +: 3]),
        .s_axi_awvalid(x_awvalid[A]), .s_axi_awready(x_awready[A]),
        .s_axi_wdata(x_wdata[A*32 +: 32]), .s_axi_wstrb(x_wstrb[A*4 +: 4]), .s_axi_wlast(x_wlast[A]),
        .s_axi_wvalid(x_wvalid[A]), .s_axi_wready(x_wready[A]),
        .s_axi_bid(x_bid[A*SIDW +: SIDW]), .s_axi_bresp(x_bresp[A*2 +: 2]),
        .s_axi_bvalid(x_bvalid[A]), .s_axi_bready(x_bready[A]),
        .s_axi_arid(x_arid[A*SIDW +: SIDW]), .s_axi_araddr(x_araddr[A*32 +: 32]),
        .s_axi_arlen(x_arlen[A*8 +: 8]), .s_axi_arsize(x_arsize[A*3 +: 3]),
        .s_axi_arburst(x_arburst[A*2 +: 2]), .s_axi_arprot(x_arprot[A*3 +: 3]),
        .s_axi_arvalid(x_arvalid[A]), .s_axi_arready(x_arready[A]),
        .s_axi_rid(x_rid[A*SIDW +: SIDW]), .s_axi_rdata(x_rdata[A*32 +: 32]),
        .s_axi_rresp(x_rresp[A*2 +: 2]), .s_axi_rlast(x_rlast[A]),
        .s_axi_rvalid(x_rvalid[A]), .s_axi_rready(x_rready[A]),
        .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
        .pstrb(pstrb), .pprot(pprot), .prdata(prdata), .pready(pready), .pslverr(pslverr));

endmodule

`default_nettype wire
