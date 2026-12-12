// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// ibus_pipe2legacy.v -- pipelined fetch port -> legacy held-request slave
// -----------------------------------------------------------------------------
// Master side (decoupled fetch, cpu_m1b_top FETCH_DECOUPLED = 1):
//   req / addr may change every cycle; gnt = accepted; rvalid / rdata / err = response
//   of the accepted request, at least one cycle after gnt, in order.
// Slave side (axil_bridge native port): req held with a stable address until ready;
//   ready qualifies rdata / err in that cycle.
// One access in flight: the address is latched at grant and held on the slave port.
// A new request can be granted in the cycle the previous one completes.
// =============================================================================
`default_nettype none
module ibus_pipe2legacy (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        m_req,
    input  wire [31:0] m_addr,
    output wire        m_gnt,
    output wire        m_rvalid,
    output wire [31:0] m_rdata,
    output wire        m_err,
    output wire        s_req,
    output wire [31:0] s_addr,
    input  wire        s_ready,
    input  wire [31:0] s_rdata,
    input  wire        s_err
);
    reg        busy;
    reg [31:0] addr_q;
    wire done  = busy && s_ready;
    assign m_gnt    = m_req && (!busy || done);
    assign s_req    = busy;
    assign s_addr   = addr_q;
    assign m_rvalid = done;
    assign m_rdata  = s_rdata;
    assign m_err    = done && s_err;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy <= 1'b0; addr_q <= 32'h0;
        end else begin
            if (m_gnt)     begin busy <= 1'b1; addr_q <= m_addr; end
            else if (done) busy <= 1'b0;
        end
    end
endmodule
`default_nettype wire
