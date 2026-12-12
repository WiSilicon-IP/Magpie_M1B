// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// tb_axi_xbar.sv -- constrained-random testbench for axi_xbar
// -----------------------------------------------------------------------------
// 2 AXI master BFMs (I/D-side stand-ins, multiple outstanding, W may lead AW)
//   -> axi_xbar (default Magpie_M1A v2 map, NS = 5)
//   -> s0..s3: axi_mem_slave (random READY/VALID, SLVERR window)
//      s4    : axi_mem_slave, or with +define+USE_APB the real axi2apb bridge
//              with 7 apb_mem_slave (system-level bus test)
// Unmapped holes check DECERR from the internal default slave.
// Checkers: axi4_checker on every master port and every slave port,
//           apb4_checker on every PSEL (USE_APB).
// Plusargs: +NTXN=<n> per master (default 3000), +PCLKDIV=<n> (USE_APB)
// Result line: "TEST PASSED" / "TEST FAILED".
// =============================================================================
`timescale 1ns/1ps

module tb_axi_xbar;
    import axi_tb_pkg::*;
    import bus_sb_pkg::*;

    localparam int NM   = 2;
    localparam int NS   = 5;
    localparam int IDW  = 4;
    localparam int SIDW = IDW + 1;
    localparam int NSLV = 8;     // SoC v1: UART I2C SPI GPIO TIMER WDT CAN SYSCTL
`ifdef USE_APB
    // Magpie_M1A configuration: m0 = I-side (ROM + SRAM only), m1 = D-side (all)
    localparam logic [NM*NS-1:0] CONN = {5'b11111, 5'b00011};
`else
    localparam logic [NM*NS-1:0] CONN = {NM*NS{1'b1}};
`endif

    logic clk = 0, rst_n = 0;
    always #1 clk = ~clk;

    int pclkdiv = 1, pcnt = 0;
    logic pclken;
    always @(posedge clk) pcnt <= (pcnt + 1 >= pclkdiv) ? 0 : pcnt + 1;
    assign pclken = (pcnt == 0);

    // ---------------- master-side buses (flattened) ----------------
    logic [NM*IDW-1:0] s_awid, s_bid, s_arid, s_rid;
    logic [NM*32-1:0]  s_awaddr, s_araddr, s_wdata, s_rdata;
    logic [NM*8-1:0]   s_awlen, s_arlen;
    logic [NM*3-1:0]   s_awsize, s_arsize, s_awprot, s_arprot;
    logic [NM*2-1:0]   s_awburst, s_arburst, s_bresp, s_rresp;
    logic [NM*4-1:0]   s_awcache, s_arcache, s_wstrb;
    logic [NM-1:0]     s_awlock, s_arlock, s_awvalid, s_awready, s_wlast, s_wvalid, s_wready;
    logic [NM-1:0]     s_bvalid, s_bready, s_arvalid, s_arready, s_rlast, s_rvalid, s_rready;

    // ---------------- slave-side buses (flattened) ----------------
    logic [NS*SIDW-1:0] m_awid, m_bid, m_arid, m_rid;
    logic [NS*32-1:0]   m_awaddr, m_araddr, m_wdata, m_rdata;
    logic [NS*8-1:0]    m_awlen, m_arlen;
    logic [NS*3-1:0]    m_awsize, m_arsize, m_awprot, m_arprot;
    logic [NS*2-1:0]    m_awburst, m_arburst, m_bresp, m_rresp;
    logic [NS*4-1:0]    m_awcache, m_arcache, m_wstrb;
    logic [NS-1:0]      m_awlock, m_arlock, m_awvalid, m_awready, m_wlast, m_wvalid, m_wready;
    logic [NS-1:0]      m_bvalid, m_bready, m_arvalid, m_arready, m_rlast, m_rvalid, m_rready;

    // ---------------- interface protection (R11) ----------------
`ifdef PAR
    localparam int PARITY = 2;     // payload parity + handshake checks
`else
    localparam int PARITY = 0;
`endif
    localparam int IDC  = (IDW + 7) / 8,  SIDC = (SIDW + 7) / 8;
    localparam int AXCK = 4 + IDC + 3,    SXCK = 4 + SIDC + 3;
    localparam int WCK  = 5, BCK = IDC + 1, SBCK = SIDC + 1, RCK = 4 + IDC + 1, SRCK = 4 + SIDC + 1;
    wire [NM*AXCK-1:0] s_awchk, s_archk;
    wire [NM*WCK-1:0]  s_wchk;
    wire [NM*BCK-1:0]  s_bchk;
    wire [NM*RCK-1:0]  s_rchk;
    wire [NM*5-1:0]    s_hchk_in, s_hchk_out;
    wire [NS*SXCK-1:0] m_awchk, m_archk;
    wire [NS*WCK-1:0]  m_wchk;
    wire [NS*SBCK-1:0] m_bchk;
    wire [NS*SRCK-1:0] m_rchk;
    wire [NS*5-1:0]    m_hchk_in, m_hchk_out;
    logic [1:0]        xbar_inj = 2'b00, br_inj = 2'b00;
    logic [NM+NS-1:0]  term_inj = '0;
    wire               xbar_err, br_err;
    wire [NM-1:0]      gen_err;
    wire [NS-1:0]      term_err;

    axi_xbar #(.NM(NM), .NS(NS), .IDW(IDW), .MAXO(4), .CONN(CONN), .PARITY(PARITY)) dut (
        .clk(clk), .rst_n(rst_n),
        .s_axi_awchk(s_awchk), .s_axi_wchk(s_wchk), .s_axi_bchk(s_bchk), .s_axi_archk(s_archk),
        .s_axi_rchk(s_rchk), .m_axi_awchk(m_awchk), .m_axi_wchk(m_wchk), .m_axi_bchk(m_bchk),
        .m_axi_archk(m_archk), .m_axi_rchk(m_rchk),
        .s_axi_hchk_in(s_hchk_in), .s_axi_hchk_out(s_hchk_out),
        .m_axi_hchk_out(m_hchk_out), .m_axi_hchk_in(m_hchk_in),
        .par_inj_i(xbar_inj), .par_err_o(xbar_err),
        .s_axi_awid(s_awid), .s_axi_awaddr(s_awaddr), .s_axi_awlen(s_awlen), .s_axi_awsize(s_awsize),
        .s_axi_awburst(s_awburst), .s_axi_awlock(s_awlock), .s_axi_awcache(s_awcache), .s_axi_awprot(s_awprot),
        .s_axi_awvalid(s_awvalid), .s_axi_awready(s_awready),
        .s_axi_wdata(s_wdata), .s_axi_wstrb(s_wstrb), .s_axi_wlast(s_wlast), .s_axi_wvalid(s_wvalid), .s_axi_wready(s_wready),
        .s_axi_bid(s_bid), .s_axi_bresp(s_bresp), .s_axi_bvalid(s_bvalid), .s_axi_bready(s_bready),
        .s_axi_arid(s_arid), .s_axi_araddr(s_araddr), .s_axi_arlen(s_arlen), .s_axi_arsize(s_arsize),
        .s_axi_arburst(s_arburst), .s_axi_arlock(s_arlock), .s_axi_arcache(s_arcache), .s_axi_arprot(s_arprot),
        .s_axi_arvalid(s_arvalid), .s_axi_arready(s_arready),
        .s_axi_rid(s_rid), .s_axi_rdata(s_rdata), .s_axi_rresp(s_rresp), .s_axi_rlast(s_rlast),
        .s_axi_rvalid(s_rvalid), .s_axi_rready(s_rready),
        .m_axi_awid(m_awid), .m_axi_awaddr(m_awaddr), .m_axi_awlen(m_awlen), .m_axi_awsize(m_awsize),
        .m_axi_awburst(m_awburst), .m_axi_awlock(m_awlock), .m_axi_awcache(m_awcache), .m_axi_awprot(m_awprot),
        .m_axi_awvalid(m_awvalid), .m_axi_awready(m_awready),
        .m_axi_wdata(m_wdata), .m_axi_wstrb(m_wstrb), .m_axi_wlast(m_wlast), .m_axi_wvalid(m_wvalid), .m_axi_wready(m_wready),
        .m_axi_bid(m_bid), .m_axi_bresp(m_bresp), .m_axi_bvalid(m_bvalid), .m_axi_bready(m_bready),
        .m_axi_arid(m_arid), .m_axi_araddr(m_araddr), .m_axi_arlen(m_arlen), .m_axi_arsize(m_arsize),
        .m_axi_arburst(m_arburst), .m_axi_arlock(m_arlock), .m_axi_arcache(m_arcache), .m_axi_arprot(m_arprot),
        .m_axi_arvalid(m_arvalid), .m_axi_arready(m_arready),
        .m_axi_rid(m_rid), .m_axi_rdata(m_rdata), .m_axi_rresp(m_rresp), .m_axi_rlast(m_rlast),
        .m_axi_rvalid(m_rvalid), .m_axi_rready(m_rready));

    // ---------------- masters + checkers ----------------
    genvar gm, gs;
    generate for (gm = 0; gm < NM; gm++) begin : g_m
        axi_master_bfm #(.NAME($sformatf("m%0d", gm)), .IDW(IDW)) u_bfm (
            .clk(clk), .rst_n(rst_n),
            .awid(s_awid[gm*IDW +: IDW]), .awaddr(s_awaddr[gm*32 +: 32]), .awlen(s_awlen[gm*8 +: 8]),
            .awsize(s_awsize[gm*3 +: 3]), .awburst(s_awburst[gm*2 +: 2]), .awlock(s_awlock[gm]),
            .awcache(s_awcache[gm*4 +: 4]), .awprot(s_awprot[gm*3 +: 3]), .awvalid(s_awvalid[gm]),
            .awready(s_awready[gm]),
            .wdata(s_wdata[gm*32 +: 32]), .wstrb(s_wstrb[gm*4 +: 4]), .wlast(s_wlast[gm]),
            .wvalid(s_wvalid[gm]), .wready(s_wready[gm]),
            .bid(s_bid[gm*IDW +: IDW]), .bresp(s_bresp[gm*2 +: 2]), .bvalid(s_bvalid[gm]), .bready(s_bready[gm]),
            .arid(s_arid[gm*IDW +: IDW]), .araddr(s_araddr[gm*32 +: 32]), .arlen(s_arlen[gm*8 +: 8]),
            .arsize(s_arsize[gm*3 +: 3]), .arburst(s_arburst[gm*2 +: 2]), .arlock(s_arlock[gm]),
            .arcache(s_arcache[gm*4 +: 4]), .arprot(s_arprot[gm*3 +: 3]), .arvalid(s_arvalid[gm]),
            .arready(s_arready[gm]),
            .rid(s_rid[gm*IDW +: IDW]), .rdata(s_rdata[gm*32 +: 32]), .rresp(s_rresp[gm*2 +: 2]),
            .rlast(s_rlast[gm]), .rvalid(s_rvalid[gm]), .rready(s_rready[gm]));
        axi4_checker #(.NAME($sformatf("chk_m%0d", gm)), .IDW(IDW), .MAX_WAIT(20000)) u_chk (
            .clk(clk), .rst_n(rst_n),
            .awid(s_awid[gm*IDW +: IDW]), .awaddr(s_awaddr[gm*32 +: 32]), .awlen(s_awlen[gm*8 +: 8]),
            .awsize(s_awsize[gm*3 +: 3]), .awburst(s_awburst[gm*2 +: 2]), .awvalid(s_awvalid[gm]),
            .awready(s_awready[gm]),
            .wdata(s_wdata[gm*32 +: 32]), .wstrb(s_wstrb[gm*4 +: 4]), .wlast(s_wlast[gm]),
            .wvalid(s_wvalid[gm]), .wready(s_wready[gm]),
            .bid(s_bid[gm*IDW +: IDW]), .bresp(s_bresp[gm*2 +: 2]), .bvalid(s_bvalid[gm]), .bready(s_bready[gm]),
            .arid(s_arid[gm*IDW +: IDW]), .araddr(s_araddr[gm*32 +: 32]), .arlen(s_arlen[gm*8 +: 8]),
            .arsize(s_arsize[gm*3 +: 3]), .arburst(s_arburst[gm*2 +: 2]), .arvalid(s_arvalid[gm]),
            .arready(s_arready[gm]),
            .rid(s_rid[gm*IDW +: IDW]), .rdata(s_rdata[gm*32 +: 32]), .rresp(s_rresp[gm*2 +: 2]),
            .rlast(s_rlast[gm]), .rvalid(s_rvalid[gm]), .rready(s_rready[gm]));
        // parity source for this master (stands in for the CPU-side generator)
        axi_par_gen #(.IDW(IDW), .PARITY(2)) u_gen (
            .clk(clk), .rst_n(rst_n),
            .awid(s_awid[gm*IDW +: IDW]), .awaddr(s_awaddr[gm*32 +: 32]), .awlen(s_awlen[gm*8 +: 8]),
            .awsize(s_awsize[gm*3 +: 3]), .awburst(s_awburst[gm*2 +: 2]), .awlock(s_awlock[gm]),
            .awcache(s_awcache[gm*4 +: 4]), .awprot(s_awprot[gm*3 +: 3]),
            .awvalid(s_awvalid[gm]), .awready(s_awready[gm]),
            .wdata(s_wdata[gm*32 +: 32]), .wstrb(s_wstrb[gm*4 +: 4]), .wlast(s_wlast[gm]),
            .wvalid(s_wvalid[gm]), .wready(s_wready[gm]),
            .bid(s_bid[gm*IDW +: IDW]), .bresp(s_bresp[gm*2 +: 2]), .bvalid(s_bvalid[gm]), .bready(s_bready[gm]),
            .arid(s_arid[gm*IDW +: IDW]), .araddr(s_araddr[gm*32 +: 32]), .arlen(s_arlen[gm*8 +: 8]),
            .arsize(s_arsize[gm*3 +: 3]), .arburst(s_arburst[gm*2 +: 2]), .arlock(s_arlock[gm]),
            .arcache(s_arcache[gm*4 +: 4]), .arprot(s_arprot[gm*3 +: 3]),
            .arvalid(s_arvalid[gm]), .arready(s_arready[gm]),
            .rid(s_rid[gm*IDW +: IDW]), .rdata(s_rdata[gm*32 +: 32]), .rresp(s_rresp[gm*2 +: 2]),
            .rlast(s_rlast[gm]), .rvalid(s_rvalid[gm]), .rready(s_rready[gm]),
            .awchk(s_awchk[gm*AXCK +: AXCK]), .wchk(s_wchk[gm*WCK +: WCK]),
            .archk(s_archk[gm*AXCK +: AXCK]), .hchk_req(s_hchk_in[gm*5 +: 5]),
            .bchk(s_bchk[gm*BCK +: BCK]), .rchk(s_rchk[gm*RCK +: RCK]),
            .hchk_rsp(s_hchk_out[gm*5 +: 5]), .inj_i(term_inj[NS + gm]), .err_o(gen_err[gm]));
    end endgenerate

    // ---------------- slaves + checkers ----------------
    localparam logic [31:0] SBASE [NS] = '{32'h0000_0000, 32'h2000_0000, 32'h0200_0000,
                                           32'h0C00_0000, 32'h1000_0000};
`ifdef USE_APB
    localparam int NMEM = NS - 1;
`else
    localparam int NMEM = NS;
`endif

    generate for (gs = 0; gs < NS; gs++) begin : g_s
        if (gs < NMEM) begin : g_mem
            axi_mem_slave #(.NAME($sformatf("s%0d", gs)), .IDW(SIDW),
                            .ERR_LO(SBASE[gs] + 32'hF00), .ERR_HI(SBASE[gs] + 32'hFFF)) u_mem (
                .clk(clk), .rst_n(rst_n),
                .awid(m_awid[gs*SIDW +: SIDW]), .awaddr(m_awaddr[gs*32 +: 32]), .awlen(m_awlen[gs*8 +: 8]),
                .awsize(m_awsize[gs*3 +: 3]), .awburst(m_awburst[gs*2 +: 2]), .awvalid(m_awvalid[gs]),
                .awready(m_awready[gs]),
                .wdata(m_wdata[gs*32 +: 32]), .wstrb(m_wstrb[gs*4 +: 4]), .wlast(m_wlast[gs]),
                .wvalid(m_wvalid[gs]), .wready(m_wready[gs]),
                .bid(m_bid[gs*SIDW +: SIDW]), .bresp(m_bresp[gs*2 +: 2]), .bvalid(m_bvalid[gs]),
                .bready(m_bready[gs]),
                .arid(m_arid[gs*SIDW +: SIDW]), .araddr(m_araddr[gs*32 +: 32]), .arlen(m_arlen[gs*8 +: 8]),
                .arsize(m_arsize[gs*3 +: 3]), .arburst(m_arburst[gs*2 +: 2]), .arvalid(m_arvalid[gs]),
                .arready(m_arready[gs]),
                .rid(m_rid[gs*SIDW +: SIDW]), .rdata(m_rdata[gs*32 +: 32]), .rresp(m_rresp[gs*2 +: 2]),
                .rlast(m_rlast[gs]), .rvalid(m_rvalid[gs]), .rready(m_rready[gs]));
            // parity terminator for this slave (stands in for the SoC-side adapter)
            axi_par_term #(.IDW(SIDW), .PARITY(2)) u_term (
                .clk(clk), .rst_n(rst_n),
                .awid(m_awid[gs*SIDW +: SIDW]), .awaddr(m_awaddr[gs*32 +: 32]), .awlen(m_awlen[gs*8 +: 8]),
                .awsize(m_awsize[gs*3 +: 3]), .awburst(m_awburst[gs*2 +: 2]), .awlock(m_awlock[gs]),
                .awcache(m_awcache[gs*4 +: 4]), .awprot(m_awprot[gs*3 +: 3]),
                .awvalid(m_awvalid[gs]), .awready(m_awready[gs]),
                .wdata(m_wdata[gs*32 +: 32]), .wstrb(m_wstrb[gs*4 +: 4]), .wlast(m_wlast[gs]),
                .wvalid(m_wvalid[gs]), .wready(m_wready[gs]),
                .bid(m_bid[gs*SIDW +: SIDW]), .bresp(m_bresp[gs*2 +: 2]), .bvalid(m_bvalid[gs]),
                .bready(m_bready[gs]),
                .arid(m_arid[gs*SIDW +: SIDW]), .araddr(m_araddr[gs*32 +: 32]), .arlen(m_arlen[gs*8 +: 8]),
                .arsize(m_arsize[gs*3 +: 3]), .arburst(m_arburst[gs*2 +: 2]), .arlock(m_arlock[gs]),
                .arcache(m_arcache[gs*4 +: 4]), .arprot(m_arprot[gs*3 +: 3]),
                .arvalid(m_arvalid[gs]), .arready(m_arready[gs]),
                .rid(m_rid[gs*SIDW +: SIDW]), .rdata(m_rdata[gs*32 +: 32]), .rresp(m_rresp[gs*2 +: 2]),
                .rlast(m_rlast[gs]), .rvalid(m_rvalid[gs]), .rready(m_rready[gs]),
                .awchk(m_awchk[gs*SXCK +: SXCK]), .wchk(m_wchk[gs*WCK +: WCK]),
                .archk(m_archk[gs*SXCK +: SXCK]), .hchk_req(m_hchk_out[gs*5 +: 5]),
                .bchk(m_bchk[gs*SBCK +: SBCK]), .rchk(m_rchk[gs*SRCK +: SRCK]),
                .hchk_rsp(m_hchk_in[gs*5 +: 5]), .inj_i(term_inj[gs]), .err_o(term_err[gs]));
        end else begin : g_noterm
            assign term_err[gs] = 1'b0;
        end
        axi4_checker #(.NAME($sformatf("chk_s%0d", gs)), .IDW(SIDW), .MAX_WAIT(20000)) u_chk (
            .clk(clk), .rst_n(rst_n),
            .awid(m_awid[gs*SIDW +: SIDW]), .awaddr(m_awaddr[gs*32 +: 32]), .awlen(m_awlen[gs*8 +: 8]),
            .awsize(m_awsize[gs*3 +: 3]), .awburst(m_awburst[gs*2 +: 2]), .awvalid(m_awvalid[gs]),
            .awready(m_awready[gs]),
            .wdata(m_wdata[gs*32 +: 32]), .wstrb(m_wstrb[gs*4 +: 4]), .wlast(m_wlast[gs]),
            .wvalid(m_wvalid[gs]), .wready(m_wready[gs]),
            .bid(m_bid[gs*SIDW +: SIDW]), .bresp(m_bresp[gs*2 +: 2]), .bvalid(m_bvalid[gs]),
            .bready(m_bready[gs]),
            .arid(m_arid[gs*SIDW +: SIDW]), .araddr(m_araddr[gs*32 +: 32]), .arlen(m_arlen[gs*8 +: 8]),
            .arsize(m_arsize[gs*3 +: 3]), .arburst(m_arburst[gs*2 +: 2]), .arvalid(m_arvalid[gs]),
            .arready(m_arready[gs]),
            .rid(m_rid[gs*SIDW +: SIDW]), .rdata(m_rdata[gs*32 +: 32]), .rresp(m_rresp[gs*2 +: 2]),
            .rlast(m_rlast[gs]), .rvalid(m_rvalid[gs]), .rready(m_rready[gs]));
    end endgenerate

`ifdef USE_APB
    // ---------------- s4 = axi2apb + 7 APB completers ----------------
    logic [31:0]        paddr, pwdata;
    logic [NSLV-1:0]    psel, pready, pslverr;
    logic               penable, pwrite;
    logic [3:0]         pstrb;
    logic [2:0]         pprot;
    logic [NSLV*32-1:0] prdata;
    localparam int A = 4;

    wire [3:0]         pwdata_chk;
    wire               pctrl_chk, pstrb_chk;
    wire [3:0]         paddr_chk;
    wire [NSLV*4-1:0]  prdata_chk;
    wire [NSLV-1:0]    presp_chk;

    axi2apb #(.IDW(SIDW), .NSLV(NSLV), .PARITY(PARITY), .APB_PARITY(PARITY > 0)) u_bridge (
        .clk(clk), .rst_n(rst_n), .pclken(pclken),
        .s_axi_awlock(m_awlock[A]), .s_axi_awcache(m_awcache[A*4 +: 4]),
        .s_axi_arlock(m_arlock[A]), .s_axi_arcache(m_arcache[A*4 +: 4]),
        .s_axi_awchk(m_awchk[A*SXCK +: SXCK]), .s_axi_wchk(m_wchk[A*WCK +: WCK]),
        .s_axi_bchk(m_bchk[A*SBCK +: SBCK]), .s_axi_archk(m_archk[A*SXCK +: SXCK]),
        .s_axi_rchk(m_rchk[A*SRCK +: SRCK]),
        .s_axi_hchk_in(m_hchk_out[A*5 +: 5]), .s_axi_hchk_out(m_hchk_in[A*5 +: 5]),
        .paddr_chk(paddr_chk), .pctrl_chk(pctrl_chk), .pwdata_chk(pwdata_chk), .pstrb_chk(pstrb_chk),
        .prdata_chk(prdata_chk), .presp_chk(presp_chk),
        .par_inj_i(br_inj), .par_err_o(br_err),
        .s_axi_awid(m_awid[A*SIDW +: SIDW]), .s_axi_awaddr(m_awaddr[A*32 +: 32]),
        .s_axi_awlen(m_awlen[A*8 +: 8]), .s_axi_awsize(m_awsize[A*3 +: 3]),
        .s_axi_awburst(m_awburst[A*2 +: 2]), .s_axi_awprot(m_awprot[A*3 +: 3]),
        .s_axi_awvalid(m_awvalid[A]), .s_axi_awready(m_awready[A]),
        .s_axi_wdata(m_wdata[A*32 +: 32]), .s_axi_wstrb(m_wstrb[A*4 +: 4]), .s_axi_wlast(m_wlast[A]),
        .s_axi_wvalid(m_wvalid[A]), .s_axi_wready(m_wready[A]),
        .s_axi_bid(m_bid[A*SIDW +: SIDW]), .s_axi_bresp(m_bresp[A*2 +: 2]),
        .s_axi_bvalid(m_bvalid[A]), .s_axi_bready(m_bready[A]),
        .s_axi_arid(m_arid[A*SIDW +: SIDW]), .s_axi_araddr(m_araddr[A*32 +: 32]),
        .s_axi_arlen(m_arlen[A*8 +: 8]), .s_axi_arsize(m_arsize[A*3 +: 3]),
        .s_axi_arburst(m_arburst[A*2 +: 2]), .s_axi_arprot(m_arprot[A*3 +: 3]),
        .s_axi_arvalid(m_arvalid[A]), .s_axi_arready(m_arready[A]),
        .s_axi_rid(m_rid[A*SIDW +: SIDW]), .s_axi_rdata(m_rdata[A*32 +: 32]),
        .s_axi_rresp(m_rresp[A*2 +: 2]), .s_axi_rlast(m_rlast[A]),
        .s_axi_rvalid(m_rvalid[A]), .s_axi_rready(m_rready[A]),
        .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
        .pstrb(pstrb), .pprot(pprot), .prdata(prdata), .pready(pready), .pslverr(pslverr));

    genvar ga;
    generate for (ga = 0; ga < NSLV; ga++) begin : g_apb
        apb_mem_slave #(.NAME($sformatf("apb%0d", ga))) u_slv (
            .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(paddr), .psel(psel[ga]),
            .penable(penable), .pwrite(pwrite), .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
            .prdata(prdata[ga*32 +: 32]), .pready(pready[ga]), .pslverr(pslverr[ga]));
        apb4_checker #(.NAME($sformatf("chk_apb%0d", ga)), .MAX_WAIT(16)) u_chk (
            .clk(clk), .rst_n(rst_n), .pclken(pclken), .paddr(paddr), .psel(psel[ga]),
            .penable(penable), .pwrite(pwrite), .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
            .prdata(prdata[ga*32 +: 32]), .pready(pready[ga]), .pslverr(pslverr[ga]));
        // completer-side check bits (stand-in for an APB_PARITY peripheral)
        axi_par_odd #(.W(32)) u_prc (.d(prdata[ga*32 +: 32]), .p(prdata_chk[ga*4 +: 4]));
        assign presp_chk[ga] = ~^{pslverr[ga], pready[ga]};
    end endgenerate

    // peripheral-side check of the bridge's APB check bits (HSR-BUS-07)
    wire [3:0] paddr_exp, pwdata_exp;
    axi_par_odd #(.W(32)) u_pae (.d(paddr),  .p(paddr_exp));
    axi_par_odd #(.W(32)) u_pwe (.d(pwdata), .p(pwdata_exp));
    logic apb_side_err;
    always @(posedge clk) begin
        apb_side_err <= rst_n && (PARITY > 0) && pclken && (|psel) &&
                        ((paddr_chk != paddr_exp) || (pctrl_chk != ~^{penable, pwrite, pprot}) ||
                         (pstrb_chk != ~^pstrb) || (pwrite && (pwdata_chk != pwdata_exp)));
    end
`else
    assign br_err = 1'b0;
    wire apb_side_err = 1'b0;
`endif

    // ---------------- reference comparison (HSR: HSR-BUS-09) ----------------
    // +define+REFCMP: the pre-R11 RTL (renamed *_ref, extracted from git by the
    // Makefile) runs on exactly the same inputs; every functional output must
    // match the DUT cycle by cycle, whatever PARITY is.
    int unsigned ref_mismatch = 0;
`ifdef REFCMP
    wire [NM*IDW-1:0]  r_s_bid, r_s_rid;
    wire [NM*32-1:0]   r_s_rdata;
    wire [NM*2-1:0]    r_s_bresp, r_s_rresp;
    wire [NM-1:0]      r_s_awready, r_s_wready, r_s_bvalid, r_s_arready, r_s_rlast, r_s_rvalid;
    wire [NS*SIDW-1:0] r_m_awid, r_m_arid;
    wire [NS*32-1:0]   r_m_awaddr, r_m_araddr, r_m_wdata;
    wire [NS*8-1:0]    r_m_awlen, r_m_arlen;
    wire [NS*3-1:0]    r_m_awsize, r_m_arsize, r_m_awprot, r_m_arprot;
    wire [NS*2-1:0]    r_m_awburst, r_m_arburst;
    wire [NS*4-1:0]    r_m_awcache, r_m_arcache, r_m_wstrb;
    wire [NS-1:0]      r_m_awlock, r_m_arlock, r_m_awvalid, r_m_wlast, r_m_wvalid, r_m_bready;
    wire [NS-1:0]      r_m_arvalid, r_m_rready;
    axi_xbar_ref #(.NM(NM), .NS(NS), .IDW(IDW), .MAXO(4), .CONN(CONN)) u_ref (
        .clk(clk), .rst_n(rst_n),
        .s_axi_awid(s_awid), .s_axi_awaddr(s_awaddr), .s_axi_awlen(s_awlen), .s_axi_awsize(s_awsize),
        .s_axi_awburst(s_awburst), .s_axi_awlock(s_awlock), .s_axi_awcache(s_awcache), .s_axi_awprot(s_awprot),
        .s_axi_awvalid(s_awvalid), .s_axi_awready(r_s_awready),
        .s_axi_wdata(s_wdata), .s_axi_wstrb(s_wstrb), .s_axi_wlast(s_wlast), .s_axi_wvalid(s_wvalid), .s_axi_wready(r_s_wready),
        .s_axi_bid(r_s_bid), .s_axi_bresp(r_s_bresp), .s_axi_bvalid(r_s_bvalid), .s_axi_bready(s_bready),
        .s_axi_arid(s_arid), .s_axi_araddr(s_araddr), .s_axi_arlen(s_arlen), .s_axi_arsize(s_arsize),
        .s_axi_arburst(s_arburst), .s_axi_arlock(s_arlock), .s_axi_arcache(s_arcache), .s_axi_arprot(s_arprot),
        .s_axi_arvalid(s_arvalid), .s_axi_arready(r_s_arready),
        .s_axi_rid(r_s_rid), .s_axi_rdata(r_s_rdata), .s_axi_rresp(r_s_rresp), .s_axi_rlast(r_s_rlast),
        .s_axi_rvalid(r_s_rvalid), .s_axi_rready(s_rready),
        .m_axi_awid(r_m_awid), .m_axi_awaddr(r_m_awaddr), .m_axi_awlen(r_m_awlen), .m_axi_awsize(r_m_awsize),
        .m_axi_awburst(r_m_awburst), .m_axi_awlock(r_m_awlock), .m_axi_awcache(r_m_awcache), .m_axi_awprot(r_m_awprot),
        .m_axi_awvalid(r_m_awvalid), .m_axi_awready(m_awready),
        .m_axi_wdata(r_m_wdata), .m_axi_wstrb(r_m_wstrb), .m_axi_wlast(r_m_wlast), .m_axi_wvalid(r_m_wvalid), .m_axi_wready(m_wready),
        .m_axi_bid(m_bid), .m_axi_bresp(m_bresp), .m_axi_bvalid(m_bvalid), .m_axi_bready(r_m_bready),
        .m_axi_arid(r_m_arid), .m_axi_araddr(r_m_araddr), .m_axi_arlen(r_m_arlen), .m_axi_arsize(r_m_arsize),
        .m_axi_arburst(r_m_arburst), .m_axi_arlock(r_m_arlock), .m_axi_arcache(r_m_arcache), .m_axi_arprot(r_m_arprot),
        .m_axi_arvalid(r_m_arvalid), .m_axi_arready(m_arready),
        .m_axi_rid(m_rid), .m_axi_rdata(m_rdata), .m_axi_rresp(m_rresp), .m_axi_rlast(m_rlast),
        .m_axi_rvalid(m_rvalid), .m_axi_rready(r_m_rready));
    wire [2047:0] dut_out = {s_awready, s_wready, s_bid, s_bresp, s_bvalid, s_arready, s_rid, s_rdata,
                             s_rresp, s_rlast, s_rvalid, m_awid, m_awaddr, m_awlen, m_awsize, m_awburst,
                             m_awlock, m_awcache, m_awprot, m_awvalid, m_wdata, m_wstrb, m_wlast, m_wvalid,
                             m_bready, m_arid, m_araddr, m_arlen, m_arsize, m_arburst, m_arlock, m_arcache,
                             m_arprot, m_arvalid, m_rready};
    wire [2047:0] ref_out = {r_s_awready, r_s_wready, r_s_bid, r_s_bresp, r_s_bvalid, r_s_arready, r_s_rid,
                             r_s_rdata, r_s_rresp, r_s_rlast, r_s_rvalid, r_m_awid, r_m_awaddr, r_m_awlen,
                             r_m_awsize, r_m_awburst, r_m_awlock, r_m_awcache, r_m_awprot, r_m_awvalid,
                             r_m_wdata, r_m_wstrb, r_m_wlast, r_m_wvalid, r_m_bready, r_m_arid, r_m_araddr,
                             r_m_arlen, r_m_arsize, r_m_arburst, r_m_arlock, r_m_arcache, r_m_arprot,
                             r_m_arvalid, r_m_rready};
`ifdef USE_APB
    wire [31:0] r_paddr, r_pwdata; wire [NSLV-1:0] r_psel; wire r_penable, r_pwrite;
    wire [3:0] r_pstrb; wire [2:0] r_pprot;
    wire [SIDW-1:0] r_bid4, r_rid4; wire [1:0] r_bresp4, r_rresp4; wire [31:0] r_rdata4;
    wire r_awready4, r_wready4, r_bvalid4, r_arready4, r_rlast4, r_rvalid4;
    axi2apb_ref #(.IDW(SIDW), .NSLV(NSLV)) u_bref (
        .clk(clk), .rst_n(rst_n), .pclken(pclken),
        .s_axi_awid(m_awid[A*SIDW +: SIDW]), .s_axi_awaddr(m_awaddr[A*32 +: 32]),
        .s_axi_awlen(m_awlen[A*8 +: 8]), .s_axi_awsize(m_awsize[A*3 +: 3]),
        .s_axi_awburst(m_awburst[A*2 +: 2]), .s_axi_awprot(m_awprot[A*3 +: 3]),
        .s_axi_awvalid(m_awvalid[A]), .s_axi_awready(r_awready4),
        .s_axi_wdata(m_wdata[A*32 +: 32]), .s_axi_wstrb(m_wstrb[A*4 +: 4]), .s_axi_wlast(m_wlast[A]),
        .s_axi_wvalid(m_wvalid[A]), .s_axi_wready(r_wready4),
        .s_axi_bid(r_bid4), .s_axi_bresp(r_bresp4), .s_axi_bvalid(r_bvalid4), .s_axi_bready(m_bready[A]),
        .s_axi_arid(m_arid[A*SIDW +: SIDW]), .s_axi_araddr(m_araddr[A*32 +: 32]),
        .s_axi_arlen(m_arlen[A*8 +: 8]), .s_axi_arsize(m_arsize[A*3 +: 3]),
        .s_axi_arburst(m_arburst[A*2 +: 2]), .s_axi_arprot(m_arprot[A*3 +: 3]),
        .s_axi_arvalid(m_arvalid[A]), .s_axi_arready(r_arready4),
        .s_axi_rid(r_rid4), .s_axi_rdata(r_rdata4), .s_axi_rresp(r_rresp4), .s_axi_rlast(r_rlast4),
        .s_axi_rvalid(r_rvalid4), .s_axi_rready(m_rready[A]),
        .paddr(r_paddr), .psel(r_psel), .penable(r_penable), .pwrite(r_pwrite), .pwdata(r_pwdata),
        .pstrb(r_pstrb), .pprot(r_pprot), .prdata(prdata), .pready(pready), .pslverr(pslverr));
    wire [255:0] dut_apb = {m_awready[A], m_wready[A], m_bid[A*SIDW +: SIDW], m_bresp[A*2 +: 2], m_bvalid[A],
                            m_arready[A], m_rid[A*SIDW +: SIDW], m_rdata[A*32 +: 32], m_rresp[A*2 +: 2],
                            m_rlast[A], m_rvalid[A], paddr, psel, penable, pwrite, pwdata, pstrb, pprot};
    wire [255:0] ref_apb = {r_awready4, r_wready4, r_bid4, r_bresp4, r_bvalid4, r_arready4, r_rid4, r_rdata4,
                            r_rresp4, r_rlast4, r_rvalid4, r_paddr, r_psel, r_penable, r_pwrite, r_pwdata,
                            r_pstrb, r_pprot};
`else
    wire [255:0] dut_apb = '0, ref_apb = '0;
`endif
    bit refcmp_on = 1;
    always @(negedge clk) if (rst_n && refcmp_on && (dut_out !== ref_out || dut_apb !== ref_apb)) begin
        ref_mismatch++;
        if (ref_mismatch <= 5) $error("REFCMP: DUT differs from pre-R11 RTL at %0t", $time);
    end
`endif

    // ---------------- protection error monitor ----------------
    // any detection outside the fault campaign is a false positive
    wire any_par_err = (PARITY > 0) && (xbar_err || br_err || (|gen_err) || (|term_err) || apb_side_err);
    int unsigned false_pos = 0;
    int unsigned n_fault = 0, n_detect = 0, max_lat = 0, bfm_err = 0, chk_fail = 0;
    logic [2047:0] snap;
    bit fault_phase = 0;
    always @(posedge clk) if (rst_n && !fault_phase && any_par_err) begin
        false_pos++;
        if (false_pos <= 5)
            $error("PARITY false positive at %0t: xbar=%b br=%b gen=%b term=%b apb=%b", $time,
                   xbar_err, br_err, gen_err, term_err, apb_side_err);
    end

    // ---------------- white-box: crossbar properties ----------------
    // a slave port never sees two masters' write bursts interleaved and
    // never gets VALID for an address outside its window
    generate for (gs = 0; gs < NS; gs++) begin : g_wb
        A_AW_IN_WINDOW: assert property (@(posedge clk) disable iff (!rst_n)
            m_awvalid[gs] |-> ((m_awaddr[gs*32 +: 32] & dut.S_MASK[gs*32 +: 32]) == dut.S_BASE[gs*32 +: 32]));
        A_AR_IN_WINDOW: assert property (@(posedge clk) disable iff (!rst_n)
            m_arvalid[gs] |-> ((m_araddr[gs*32 +: 32] & dut.S_MASK[gs*32 +: 32]) == dut.S_BASE[gs*32 +: 32]));
        // W beats only from the master that owns the write slot
        A_W_OWNER: assert property (@(posedge clk) disable iff (!rst_n)
            m_wvalid[gs] |-> (dut.g_slv[gs].wslot || dut.g_slv[gs].aw_any));
        // arbitration fairness / contention coverage
        C_AW_CONTENTION: cover property (@(posedge clk) disable iff (!rst_n)
            &dut.aw_req[gs*NM +: NM]);
        C_AR_CONTENTION: cover property (@(posedge clk) disable iff (!rst_n)
            &dut.ar_req[gs*NM +: NM]);
    end endgenerate

    // master-side: target switch stall happens (ordering rule exercised)
    generate for (gm = 0; gm < NM; gm++) begin : g_wbm
        C_AR_SWITCH_STALL: cover property (@(posedge clk) disable iff (!rst_n)
            s_arvalid[gm] && dut.g_mst[gm].rd_busy && !dut.g_mst[gm].ar_allow);
        C_AW_SWITCH_STALL: cover property (@(posedge clk) disable iff (!rst_n)
            s_awvalid[gm] && dut.g_mst[gm].wr_busy && !dut.g_mst[gm].aw_allow);
        C_MAXO_READ: cover property (@(posedge clk) disable iff (!rst_n)
            dut.g_mst[gm].rd_cnt == 4);
        C_MAXO_WRITE: cover property (@(posedge clk) disable iff (!rst_n)
            dut.g_mst[gm].wr_cnt == 4);
    end endgenerate

    covergroup cg_xbar @(posedge clk iff rst_n);
        option.per_instance = 1;
        aw_cont: coverpoint ($countones(dut.aw_req)) { bins one = {1}; bins two_plus = {[2:$]}; }
        ar_cont: coverpoint ($countones(dut.ar_req)) { bins one = {1}; bins two_plus = {[2:$]}; }
        rd_out0: coverpoint dut.g_mst[0].rd_cnt { bins c[] = {[0:4]}; }
        wr_out0: coverpoint dut.g_mst[0].wr_cnt { bins c[] = {[0:4]}; }
        rd_out1: coverpoint dut.g_mst[1].rd_cnt { bins c[] = {[0:4]}; }
        wr_out1: coverpoint dut.g_mst[1].wr_cnt { bins c[] = {[0:4]}; }
    endgroup
    cg_xbar u_cg_xbar = new();

    // ---------------- stimulus ----------------
    bus_model model;
    int ntxn = 3000;

    initial begin
        int done_m[NM];
        int phase = 0;
        axi_txn ph[$];
        region_t r;
        if (!$value$plusargs("NTXN=%d", ntxn)) ntxn = 3000;
        if (!$value$plusargs("PCLKDIV=%d", pclkdiv)) pclkdiv = 1;
`ifdef USE_APB
        $display("tb_axi_xbar (USE_APB): NTXN/master=%0d PCLKDIV=%0d", ntxn, pclkdiv);
        model = new(4 + NSLV + 1, NM);
`else
        $display("tb_axi_xbar: NTXN/master=%0d", ntxn);
        model = new(NS, NM);
`endif
        model.id_max = (1 << IDW) - 1;
        if (CONN != {NM*NS{1'b1}}) for (int mm = 0; mm < NM; mm++) model.conn[mm] = CONN[mm*NS +: NS];
        r = new("rom",   R_MEM, 32'h0000_0000, 32'h0000_4000, 10, 0, 32'h0000_0F00, 32'h0000_0FFF);
        model.regions.push_back(r);
        r = new("sram",  R_MEM, 32'h2000_0000, 32'h0002_0000, 20, 1, 32'h2000_0F00, 32'h2000_0FFF);
        model.regions.push_back(r);
        r = new("clint", R_MEM, 32'h0200_0000, 32'h0001_0000, 10, 2, 32'h0200_0F00, 32'h0200_0FFF);
        model.regions.push_back(r);
        r = new("plic",  R_MEM, 32'h0C00_0000, 32'h0400_0000, 10, 3, 32'h0C00_0F00, 32'h0C00_0FFF);
        model.regions.push_back(r);
`ifdef USE_APB
        r = new("apb",   R_APB, 32'h1000_0000, 32'h0001_0000, 20, 4, , , NSLV);
`else
        r = new("apb",   R_MEM, 32'h1000_0000, 32'h0001_0000, 15, 4, 32'h1000_0F00, 32'h1000_0FFF);
`endif
        model.regions.push_back(r);
        model.holes.push_back(32'h0000_4000);   // just above ROM
        model.holes.push_back(32'h2002_0000);   // just above SRAM
        model.holes.push_back(32'h0201_0000);   // just above CLINT
        model.holes.push_back(32'h1001_0000);   // just above APB
        model.holes.push_back(32'h4000_0000);
        model.holes.push_back(32'hFFFF_F000);
        model.hole_weight = 4;

        foreach (done_m[i]) done_m[i] = 0;
        g_m[0].u_bfm.max_outs = 8;
        g_m[1].u_bfm.max_outs = 8;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        while (done_m[0] < ntxn || done_m[1] < ntxn) begin
            int n;
            bit focus, focus_dir;
            model.new_phase();
            ph.delete();
            // vary traffic shape per phase
            case ($urandom_range(3))
                0: begin g_m[0].u_bfm.gap_pct = 0;  g_m[1].u_bfm.gap_pct = 0;  end
                1: begin g_m[0].u_bfm.gap_pct = 50; g_m[1].u_bfm.gap_pct = 10; end
                default: begin g_m[0].u_bfm.gap_pct = 20; g_m[1].u_bfm.gap_pct = 20; end
            endcase
            g_m[0].u_bfm.bp_pct = $urandom_range(50);
            g_m[1].u_bfm.bp_pct = $urandom_range(50);
            // focus phase (1 in 4): one region, one direction, no gaps ->
            // fills the per-master outstanding limit (MAXO) and makes both
            // masters contend for the same slave port
            focus     = ($urandom_range(3) == 0);
            focus_dir = $urandom_range(1);
            model.only_region = focus ? $urandom_range(model.regions.size() - 1) : -1;
            if (focus) begin
                g_m[0].u_bfm.gap_pct = 0; g_m[1].u_bfm.gap_pct = 0;
            end
            // a phase: interleave transactions of both masters
            n = focus ? $urandom_range(24, 8) : $urandom_range(16, 2);
            for (int i = 0; i < n; i++) begin
                automatic int m = $urandom_range(NM - 1);
                axi_txn t;
                if (done_m[m] >= ntxn) m = 1 - m;
                if (done_m[m] >= ntxn) break;
                t = model.gen(m, focus, focus_dir);
                if (t == null) continue;
                ph.push_back(t);
                done_m[m]++;
            end
            // issue per master in parallel so both have traffic outstanding
            fork
                fork
                    begin
                        foreach (ph[i]) if (ph[i].mst == 0) g_m[0].u_bfm.issue(ph[i]);
                        g_m[0].u_bfm.wait_idle();
                    end
                    begin
                        foreach (ph[i]) if (ph[i].mst == 1) g_m[1].u_bfm.issue(ph[i]);
                        g_m[1].u_bfm.wait_idle();
                    end
                join
                begin repeat (400000) @(posedge clk); $fatal(1, "timeout in phase %0d", phase); end
            join_any
            disable fork;
            foreach (ph[i]) model.check(ph[i], (ph[i].t_done - ph[i].t_issue) / 2);
            g_m[0].u_bfm.done_q.delete();
            g_m[1].u_bfm.done_q.delete();
            phase++;
        end

        repeat (20) @(posedge clk);
        // functional verdict is taken before the fault campaign, which
        // corrupts signals on purpose (protocol checkers fire there)
        bfm_err  = g_m[0].u_bfm.n_err + g_m[1].u_bfm.n_err;
        chk_fail = chk_fails();
`ifdef PAR
        refcmp_on = 0;
        fault_campaign();
`endif
        $display("------------------------------------------------------------");
        $display("tb_axi_xbar: txns=%0d read-beats=%0d scoreboard-fail=%0d bfm-err=%0d chk-fail=%0d",
                 model.n_checked, model.n_beats, model.n_fail, bfm_err, chk_fail);
        $display("coverage: txn=%0.2f%% xbar=%0.2f%%",
                 model.cg_txn.get_inst_coverage(), u_cg_xbar.get_inst_coverage());
        $display("protection: PARITY=%0d false-positives=%0d ref-mismatch=%0d faults=%0d detected=%0d max-latency=%0d",
                 PARITY, false_pos, ref_mismatch, n_fault, n_detect, max_lat);
        if (model.n_fail == 0 && bfm_err == 0 && chk_fail == 0 &&
            false_pos == 0 && ref_mismatch == 0 && n_detect == n_fault && max_lat <= 2)
            $display("TEST PASSED");
        else
            $display("TEST FAILED");
        $finish;
    end

    // =========================================================================
    // fault-injection campaign (+define+PAR, needs USE_APB)
    // Each fault: reset, start one transaction on the D-side master, wait for
    // the trigger beat, corrupt ONE bit for ONE cycle (or upset one register
    // bit), then require the expected detector to fire within 2 clocks.
    // =========================================================================

    task automatic sys_reset();
        rst_n = 0;
        g_m[0].u_bfm.flush(); g_m[1].u_bfm.flush();
        xbar_inj = 0; br_inj = 0; term_inj = '0;
        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (4) @(posedge clk);
    endtask

    task automatic start_txn(bit wr, logic [31:0] addr, logic [7:0] len);
        axi_txn t = new();
        t.mst = 1; t.is_wr = wr; t.id = 4'h5; t.addr = addr; t.len = len;
        t.size = 3'd2; t.burst = INCR; t.prot = 3'b010;
        for (int i = 0; i <= len; i++) begin
            t.wdata.push_back(32'hA5C3_0000 + i);
            t.wstrb.push_back(4'hF);
        end
        g_m[1].u_bfm.gap_pct = 0;
        g_m[1].u_bfm.bp_pct  = 50;
        g_m[1].u_bfm.issue(t);
    endtask

    // wait (at negedge) for COND, flip MASK on SIG for one cycle, then look for DET
`define FAULT(a_id, a_hsr, a_what, a_wr, a_addr, a_len, a_cond, a_sig, a_mask, a_det) \
    begin \
        int lat; bit trig; \
        sys_reset(); start_txn(a_wr, a_addr, a_len); \
        trig = 0; \
        for (int k = 0; k < 5000; k++) begin @(negedge clk); if (a_cond) begin trig = 1; break; end end \
        n_fault++; \
        if (!trig) $error("FAULT %0d (%s): trigger never seen", a_id, a_what); \
        else begin \
            snap = a_sig; force a_sig = snap[$bits(a_sig)-1:0] ^ (a_mask); \
            @(posedge clk); #0.2 release a_sig; \
            lat = (a_det) ? 1 : 0;   /* registered detectors update at the flip edge */ \
            for (int k = 2; k <= 3; k++) begin @(posedge clk); #0.1 if ((a_det) && lat == 0) lat = k; end \
            if (lat > 0 && lat <= 2) n_detect++; \
            if (lat == 0) max_lat = 99; else if (lat > max_lat) max_lat = lat; \
            $display("FAULT %0d  HSR: %s  %-38s  %s (latency %0d clk)", a_id, a_hsr, a_what, \
                     (lat > 0 && lat <= 2) ? "detected" : "MISSED", lat); \
        end \
    end

    // self-test injection: hold the inject input during a transaction
`define INJECT(a_id, a_hsr, a_what, a_wr, a_addr, a_inj, a_val, a_det) \
    begin \
        bit hit; \
        sys_reset(); a_inj = a_val; start_txn(a_wr, a_addr, 8'd0); \
        hit = 0; \
        for (int k = 0; k < 2000 && !hit; k++) begin @(posedge clk); #0.1 if (a_det) hit = 1; end \
        n_fault++; if (hit) n_detect++; \
        $display("FAULT %0d  HSR: %s  %-38s  %s", a_id, a_hsr, a_what, hit ? "detected" : "MISSED"); \
        a_inj = 0; \
    end

`ifdef PAR
    task automatic fault_campaign();
        localparam logic [31:0] SRAM = 32'h2000_0100, CLINT = 32'h0200_0100, APB3 = 32'h1000_3010;
        fault_phase = 1;
        $display("---- fault-injection campaign ----");
        // AW / AR address and control (HSR-BUS-01)
        `FAULT(1,  "HSR-BUS-01", "AW addr bit, xbar->SRAM",       1, SRAM, 0, m_awvalid[1], m_awaddr, 64'h1 << (32+6), term_err[1])
        `FAULT(2,  "HSR-BUS-01", "AR addr bit, xbar->SRAM",       0, SRAM, 0, m_arvalid[1], m_araddr, 64'h1 << (32+9), term_err[1])
        `FAULT(3,  "HSR-BUS-01", "AW len bit, xbar->SRAM",        1, SRAM, 3, m_awvalid[1], m_awlen,  16'h1 << (8+1), term_err[1])
        `FAULT(4,  "HSR-BUS-01", "AW check bit, master->xbar",    1, SRAM, 0, s_awvalid[1], s_awchk,  1 << (AXCK+2), xbar_err)
        `FAULT(5,  "HSR-BUS-01", "AR prot bit, xbar->axi2apb",    0, APB3, 0, m_arvalid[4], m_arprot, 15'h1 << (12+1), br_err)
        // W data and strobe (HSR-BUS-03)
        `FAULT(6,  "HSR-BUS-03", "W data bit, xbar->SRAM",        1, SRAM, 3, m_wvalid[1], m_wdata, 160'h1 << (32+17), term_err[1])
        `FAULT(7,  "HSR-BUS-03", "W strobe bit, xbar->SRAM",      1, SRAM, 0, m_wvalid[1], m_wstrb, 20'h1 << (4+2), term_err[1])
        `FAULT(8,  "HSR-BUS-03", "W check bit, master->xbar",     1, SRAM, 0, s_wvalid[1], s_wchk,  1 << (WCK+1), xbar_err)
        `FAULT(9,  "HSR-BUS-03", "W data bit, xbar->axi2apb",     1, APB3, 0, m_wvalid[4], m_wdata, 160'h1 << (128+30), br_err)
        // B / R responses (HSR-BUS-04)
        `FAULT(10, "HSR-BUS-04", "R data bit, xbar->master",      0, SRAM, 3, s_rvalid[1], s_rdata, 64'h1 << (32+3), gen_err[1])
        `FAULT(11, "HSR-BUS-04", "R data check bit, SRAM->xbar",  0, SRAM, 0, m_rvalid[1], m_rchk, 1 << (SRCK+2), xbar_err)
        `FAULT(12, "HSR-BUS-04", "R id check bit, SRAM->xbar",    0, SRAM, 0, m_rvalid[1], m_rchk, 1 << (SRCK+4), xbar_err)
        `FAULT(13, "HSR-BUS-04", "B resp bit, xbar->master",      1, SRAM, 0, s_bvalid[1], s_bresp, 4'h1 << (2+1), gen_err[1])
        `FAULT(14, "HSR-BUS-04", "B resp check bit, SRAM->xbar",  1, SRAM, 0, m_bvalid[1], m_bchk, 1 << (SBCK+1), xbar_err)
        `FAULT(15, "HSR-BUS-04", "R data bit, axi2apb->xbar",     0, APB3, 0, m_rvalid[4], m_rdata, 160'h1 << (128+7), xbar_err)
        // VALID / READY (HSR-BUS-05)
        `FAULT(16, "HSR-BUS-05", "phantom AWVALID, xbar->CLINT",  0, SRAM, 0, m_arvalid[1], m_awvalid, 5'b00100, term_err[2])
        `FAULT(17, "HSR-BUS-05", "orphan BVALID, CLINT->xbar",    0, SRAM, 0, m_arvalid[1], m_bvalid,  5'b00100, xbar_err)
        `FAULT(18, "HSR-BUS-05", "WREADY copy bit, xbar->master", 1, SRAM, 0, s_wvalid[1], s_hchk_out, 10'h1 << (5+1), gen_err[1])
        `FAULT(19, "HSR-BUS-05", "RREADY dropped copy, SRAM side", 0, SRAM, 0, m_arvalid[1], m_hchk_out, 25'h1 << (5+4), term_err[1])
        // axi2apb internal registers (HSR-BUS-06)
        `FAULT(20, "HSR-BUS-06", "axi2apb addr_q upset",          0, APB3, 0, u_bridge.state == 3'd2, u_bridge.addr_q, 32'h1 << 9, br_err)
        `FAULT(21, "HSR-BUS-06", "axi2apb wdata_q upset",         1, APB3, 0, u_bridge.state == 3'd2, u_bridge.wdata_q, 32'h1 << 26, br_err)
        `FAULT(22, "HSR-BUS-06", "axi2apb id_q upset",            1, APB3, 0, u_bridge.state == 3'd2, u_bridge.id_q, 5'h1 << 1, br_err)
        `FAULT(23, "HSR-BUS-06", "axi2apb len_q upset",           0, APB3, 2, u_bridge.state == 3'd2, u_bridge.len_q, 8'h1 << 4, br_err)
        // APB side (HSR-BUS-07)
        `FAULT(24, "HSR-BUS-07", "PRDATA check bit, completer->bridge", 0, APB3, 0, (penable && psel[3] && pready[3] && pclken), prdata_chk, 32'h1 << (12+1), br_err)
        `FAULT(25, "HSR-BUS-07", "PREADY/PSLVERR check, completer->bridge", 0, APB3, 0, (penable && psel[3] && pclken), presp_chk, 8'h1 << 3, br_err)
        `FAULT(26, "HSR-BUS-07", "PADDR bit, axi2apb->completer", 0, APB3, 0, (psel[3] && pclken), paddr, 32'h1 << 5, apb_side_err)
        `FAULT(27, "HSR-BUS-07", "PWDATA bit, axi2apb->completer", 1, APB3, 0, (psel[3] && pwrite && pclken), pwdata, 32'h1 << 19, apb_side_err)
        // self-test injection paths (latent-fault test of the checkers)
        `INJECT(28, "HSR-BUS-01", "inject: xbar request check",   1, SRAM, xbar_inj, 2'b01, xbar_err)
        `INJECT(29, "HSR-BUS-04", "inject: xbar response check",  0, SRAM, xbar_inj, 2'b10, xbar_err)
        `INJECT(30, "HSR-BUS-01", "inject: axi2apb request check", 0, APB3, br_inj,  2'b01, br_err)
        `INJECT(31, "HSR-BUS-06", "inject: axi2apb register check", 0, APB3, br_inj,  2'b10, br_err)
        sys_reset();
        fault_phase = 0;
    endtask
`undef FAULT
`undef INJECT
`endif

    function automatic int chk_fails();
        int s = g_m[0].u_chk.n_fail + g_m[1].u_chk.n_fail;
        s += g_s[0].u_chk.n_fail + g_s[1].u_chk.n_fail + g_s[2].u_chk.n_fail;
        s += g_s[3].u_chk.n_fail + g_s[4].u_chk.n_fail;
`ifdef USE_APB
        s += g_apb[0].u_chk.n_fail + g_apb[1].u_chk.n_fail + g_apb[2].u_chk.n_fail;
        s += g_apb[3].u_chk.n_fail + g_apb[4].u_chk.n_fail + g_apb[5].u_chk.n_fail;
        s += g_apb[6].u_chk.n_fail + g_apb[7].u_chk.n_fail;
`endif
        return s;
    endfunction

endmodule
