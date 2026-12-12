// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_par_term.v -- interface-protection adapter for an AXI4 SLAVE that has
//                   no check bits of its own (safety mechanism R11)
// -----------------------------------------------------------------------------
// Sits beside an axi_xbar master port and the slave (ROM, SRAM, CLINT, PLIC
// ...). Checks the request check bits arriving from the crossbar (AW/AR/W and
// the VALID/READY copies the crossbar owns) and generates the response check
// bits (B/R and the copies the slave side owns).
// Place it as close to the slave as possible; logic inside the slave is
// outside the check (memories are covered by ECC).
// IDW here is the slave-side ID width of the crossbar (IDW + clog2(NM)).
// Layouts: see axi_par_lib.v.  PARITY: 1 = payload, 2 = payload + handshake.
// =============================================================================

`default_nettype none

module axi_par_term #(
    parameter integer AW     = 32,
    parameter integer DW     = 32,
    parameter integer IDW    = 5,
    parameter integer PARITY = 1,
    // derived -- do not override
    parameter integer IDC  = (IDW + 7) / 8,
    parameter integer AXCK = AW / 8 + IDC + 3,
    parameter integer WCK  = DW / 8 + 1,
    parameter integer BCK  = IDC + 1,
    parameter integer RCK  = DW / 8 + IDC + 1
) (
    input  wire            clk,
    input  wire            rst_n,
    // AXI4 signals, observed (all inputs)
    input  wire [IDW-1:0]  awid,   input wire [AW-1:0] awaddr, input wire [7:0] awlen,
    input  wire [2:0]      awsize, input wire [1:0]    awburst, input wire      awlock,
    input  wire [3:0]      awcache, input wire [2:0]   awprot,
    input  wire            awvalid, input wire         awready,
    input  wire [DW-1:0]   wdata,  input wire [DW/8-1:0] wstrb, input wire     wlast,
    input  wire            wvalid, input wire          wready,
    input  wire [IDW-1:0]  bid,    input wire [1:0]    bresp,
    input  wire            bvalid, input wire          bready,
    input  wire [IDW-1:0]  arid,   input wire [AW-1:0] araddr, input wire [7:0] arlen,
    input  wire [2:0]      arsize, input wire [1:0]    arburst, input wire      arlock,
    input  wire [3:0]      arcache, input wire [2:0]   arprot,
    input  wire            arvalid, input wire         arready,
    input  wire [IDW-1:0]  rid,    input wire [DW-1:0] rdata, input wire [1:0] rresp,
    input  wire            rlast,  input wire          rvalid, input wire       rready,
    // received request check bits <- axi_xbar m_axi_awchk / wchk / archk / hchk_out
    input  wire [AXCK-1:0] awchk,
    input  wire [WCK-1:0]  wchk,
    input  wire [AXCK-1:0] archk,
    input  wire [4:0]      hchk_req,     // ~{rready, bready, arvalid, wvalid, awvalid}
    // generated response check bits -> axi_xbar m_axi_bchk / rchk / hchk_in
    output wire [BCK-1:0]  bchk,
    output wire [RCK-1:0]  rchk,
    output wire [4:0]      hchk_rsp,     // ~{rvalid, bvalid, arready, wready, awready}
    input  wire            inj_i,        // self-test: invert the request compare
    output reg             err_o         // registered error pulse
);

    wire [AXCK-1:0] aw_exp, ar_exp;
    wire [WCK-1:0]  w_exp;
    axi_par_ax #(.AW(AW), .IDW(IDW)) u_aw (.id(awid), .addr(awaddr), .len(awlen),
        .size(awsize), .burst(awburst), .lock(awlock), .cache(awcache), .prot(awprot),
        .chk(aw_exp));
    axi_par_ax #(.AW(AW), .IDW(IDW)) u_ar (.id(arid), .addr(araddr), .len(arlen),
        .size(arsize), .burst(arburst), .lock(arlock), .cache(arcache), .prot(arprot),
        .chk(ar_exp));
    axi_par_w #(.DW(DW)) u_w (.data(wdata), .strb(wstrb), .last(wlast), .chk(w_exp));

    axi_par_b #(.IDW(IDW)) u_b (.id(bid), .resp(bresp), .chk(bchk));
    axi_par_r #(.DW(DW), .IDW(IDW)) u_r (.id(rid), .data(rdata), .resp(rresp),
        .last(rlast), .chk(rchk));
    assign hchk_rsp = ~{rvalid, bvalid, arready, wready, awready};

    wire e_aw = awvalid && ((aw_exp ^ {{(AXCK-1){1'b0}}, inj_i}) != awchk);
    wire e_ar = arvalid && ((ar_exp ^ {{(AXCK-1){1'b0}}, inj_i}) != archk);
    wire e_w  = wvalid  && ((w_exp  ^ {{(WCK-1){1'b0}},  inj_i}) != wchk);
    wire e_hs = (PARITY > 1) &&
                (hchk_req != ~{rready, bready, arvalid, wvalid, awvalid});

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) err_o <= 1'b0;
        else        err_o <= e_aw || e_ar || e_w || e_hs;
    end

endmodule

`default_nettype wire
