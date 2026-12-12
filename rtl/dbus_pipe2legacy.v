// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// dbus_pipe2legacy.v -- pipelined data port -> legacy held-request slave
// -----------------------------------------------------------------------------
// Data-side counterpart of ibus_pipe2legacy (M1B P2.0 / m1b).
// Master side (m1b data port, OBI style): req / addr / we / be / wdata may change every
//   cycle; gnt = accepted; rvalid / rdata / err = response of the accepted access (reads
//   and writes), at least one cycle after gnt, in order.
// Slave side (SoC native dbus: soc_mem_fastpath legacy mode or axil_bridge): req held with
//   stable address / we / wstrb / wdata until ready; ready qualifies rdata / err (a write
//   may be ready in the cycle it is presented).
// One access in flight: the request is latched at grant and held on the slave port; a new
// request can be granted in the cycle the previous one completes.
// =============================================================================
`default_nettype none
module dbus_pipe2legacy (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        m_req,
    input  wire [31:0] m_addr,
    input  wire        m_we,
    input  wire [ 3:0] m_be,
    input  wire [31:0] m_wdata,
    output wire        m_gnt,
    output wire        m_rvalid,
    output wire [31:0] m_rdata,
    output wire        m_err,
    output wire        s_req,
    output wire [31:0] s_addr,
    output wire        s_we,
    output wire [ 3:0] s_wstrb,
    output wire [31:0] s_wdata,
    input  wire        s_ready,
    input  wire [31:0] s_rdata,
    input  wire        s_err
);
    reg        busy, we_q;
    reg [31:0] addr_q, wdata_q;
    reg [ 3:0] be_q;
    wire done  = busy && s_ready;
    assign m_gnt    = m_req && (!busy || done);
    assign s_req    = busy;
    assign s_addr   = addr_q;
    assign s_we     = we_q;
    assign s_wstrb  = we_q ? be_q : 4'h0;     // SoC dbus: a read has wstrb = 0
    assign s_wdata  = wdata_q;
    assign m_rvalid = done;
    assign m_rdata  = s_rdata;
    assign m_err    = done && s_err;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy <= 1'b0; we_q <= 1'b0; addr_q <= 32'h0; wdata_q <= 32'h0; be_q <= 4'h0;
        end else begin
            if (m_gnt) begin
                busy <= 1'b1; addr_q <= m_addr; we_q <= m_we; be_q <= m_be; wdata_q <= m_wdata;
            end else if (done) begin
                busy <= 1'b0;
            end
        end
    end
endmodule
`default_nettype wire
