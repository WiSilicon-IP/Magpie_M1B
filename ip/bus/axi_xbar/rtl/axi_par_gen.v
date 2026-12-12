// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_par_gen.v -- interface-protection adapter for an AXI4 MASTER that has
//                  no check bits of its own (safety mechanism R11)
// -----------------------------------------------------------------------------
// Sits beside (not in) the AXI path between a master and an axi_xbar slave
// port. Generates the request check bits (AW/AR/W, and the VALID/READY
// inverted copies the master side owns) and checks the response check bits
// coming back (B/R, and the READY/VALID copies the crossbar owns).
// Coverage: everything after this adapter (wires, crossbar, slaves). Place it
// as close to the master as possible; logic inside the master is outside the
// check (for the lockstep CPU it is covered by the lockstep comparator).
// Layouts: see axi_par_lib.v.  PARITY: 1 = payload, 2 = payload + handshake.
// =============================================================================

`default_nettype none

module axi_par_gen #(
    parameter integer AW     = 32,
    parameter integer DW     = 32,
    parameter integer IDW    = 4,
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
    // generated request check bits -> axi_xbar s_axi_awchk / wchk / archk / hchk_in
    output wire [AXCK-1:0] awchk,
    output wire [WCK-1:0]  wchk,
    output wire [AXCK-1:0] archk,
    output wire [4:0]      hchk_req,     // ~{rready, bready, arvalid, wvalid, awvalid}
    // received response check bits <- axi_xbar s_axi_bchk / rchk / hchk_out
    input  wire [BCK-1:0]  bchk,
    input  wire [RCK-1:0]  rchk,
    input  wire [4:0]      hchk_rsp,     // ~{rvalid, bvalid, arready, wready, awready}
    input  wire            inj_i,        // self-test: invert the response compare
    output reg             err_o         // registered error pulse
);

    axi_par_ax #(.AW(AW), .IDW(IDW)) u_aw (.id(awid), .addr(awaddr), .len(awlen),
        .size(awsize), .burst(awburst), .lock(awlock), .cache(awcache), .prot(awprot),
        .chk(awchk));
    axi_par_ax #(.AW(AW), .IDW(IDW)) u_ar (.id(arid), .addr(araddr), .len(arlen),
        .size(arsize), .burst(arburst), .lock(arlock), .cache(arcache), .prot(arprot),
        .chk(archk));
    axi_par_w #(.DW(DW)) u_w (.data(wdata), .strb(wstrb), .last(wlast), .chk(wchk));
    assign hchk_req = ~{rready, bready, arvalid, wvalid, awvalid};

    wire [BCK-1:0] b_exp;
    wire [RCK-1:0] r_exp;
    axi_par_b #(.IDW(IDW)) u_b (.id(bid), .resp(bresp), .chk(b_exp));
    axi_par_r #(.DW(DW), .IDW(IDW)) u_r (.id(rid), .data(rdata), .resp(rresp),
        .last(rlast), .chk(r_exp));

    wire e_b  = bvalid && ((b_exp ^ {{(BCK-1){1'b0}}, inj_i}) != bchk);
    wire e_r  = rvalid && ((r_exp ^ {{(RCK-1){1'b0}}, inj_i}) != rchk);
    wire e_hs = (PARITY > 1) &&
                (hchk_rsp != ~{rvalid, bvalid, arready, wready, awready});

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) err_o <= 1'b0;
        else        err_o <= e_b || e_r || e_hs;
    end

endmodule

`default_nettype wire
