// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_xbar_decerr.v -- per-master default slave of axi_xbar
// -----------------------------------------------------------------------------
// Answers every access that hits no slave window with DECERR (2'b11):
//   write: accepts the AW and all W beats up to WLAST, then one B (DECERR)
//   read : accepts the AR, then returns ARLEN+1 beats of RDATA=0 / DECERR
// One transaction per direction at a time (READY low while busy).
// =============================================================================

`default_nettype none

module axi_xbar_decerr #(
    parameter integer IDW = 4
) (
    input  wire           clk,
    input  wire           rst_n,
    // write
    input  wire           aw_req,
    input  wire [IDW-1:0] awid,
    output wire           awready,
    input  wire           w_req,
    input  wire           wlast,
    output wire           wready,
    output reg  [IDW-1:0] bid,
    output wire           bvalid,
    input  wire           bready,
    // read
    input  wire           ar_req,
    input  wire [IDW-1:0] arid,
    input  wire [7:0]     arlen,
    output wire           arready,
    output reg  [IDW-1:0] rid,
    output wire           rlast,
    output wire           rvalid,
    input  wire           rready
);

    // ---------------- write ----------------
    reg aw_done, w_done;
    wire bpend = aw_done && w_done;

    assign awready = !aw_done;
    // W beats only while the AW that owns them is presented or accepted
    assign wready  = !w_done && (aw_done || aw_req);
    assign bvalid  = bpend;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_done <= 1'b0;
            w_done  <= 1'b0;
            bid     <= {IDW{1'b0}};
        end else if (bpend) begin
            if (bready) begin
                aw_done <= 1'b0;
                w_done  <= 1'b0;
            end
        end else begin
            if (aw_req && awready) begin
                aw_done <= 1'b1;
                bid     <= awid;
            end
            if (w_req && wready && wlast)
                w_done <= 1'b1;
        end
    end

    // ---------------- read ----------------
    reg       rbusy;
    reg [7:0] rcnt;

    assign arready = !rbusy;
    assign rvalid  = rbusy;
    assign rlast   = rbusy && (rcnt == 8'd0);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rbusy <= 1'b0;
            rcnt  <= 8'd0;
            rid   <= {IDW{1'b0}};
        end else if (!rbusy) begin
            if (ar_req) begin
                rbusy <= 1'b1;
                rcnt  <= arlen;
                rid   <= arid;
            end
        end else if (rready) begin
            if (rcnt == 8'd0) rbusy <= 1'b0;
            else              rcnt  <= rcnt - 8'd1;
        end
    end

endmodule

`default_nettype wire
