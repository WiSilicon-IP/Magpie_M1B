// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// soc_mem_fastpath.v -- CPU native bus straight onto the ROM / SRAM register bus
// -----------------------------------------------------------------------------
// v1.4 (ADR-0031). Sits between cpu_m1b_top and axil_bridge. Accesses that fall
// in the ROM or SRAM window go directly to the memory register bus; every other
// address is passed to the AXI bridge unchanged. The two axi4_to_reg slaves that
// used to own the memories (debugger SBA and any other AXI master) reach them
// through this block as a third requester.
//
// Wait states with READ_LATENCY = 1 (synchronous-read memories):
//   fetch      1   (2 when FETCH_REG = 1: the address is registered first)
//   data read  1
//   data write 0
// With READ_LATENCY = 0 (behavioural combinational-read memories) reads take 0.
// ECC memories add their own handshake: m_busy holds a new access off, m_rhold
// stretches a read by one cycle (corrected word), m_rerr is reported by the
// memory on the safety path and is not turned into a bus error here.
//
// Memory index: 0 = ROM, 1 = SRAM.
// Arbitration per memory, one access per cycle:
//   1. AXI entry (x_*): its reg_en is a one-cycle pulse that cannot be stretched,
//      so it is served in the cycle it arrives. It is only allowed to arrive when
//      x_busy = 0 (registered conditions only). At most one cycle in three.
//   2. CPU data port.
//   3. CPU fetch port.
//   No new access starts on a memory in the cycle(s) in which a previous read of
//   that memory is still returning data (keeps the ECC correction cycle private
//   and keeps the late read-hold signal out of the arbitration).
//
// CPU writes to the ROM window are NOT taken here: they go to the AXI bridge and
// come back through the AXI entry, so the SLVERR / bus-error reporting is unchanged.
//
// Timing notes (fetch address is the late signal):
//   * ibus_ready / ibus_rdata are selected by registered state only.
//   * the fetch address enters the memory address mux in its last stage.
//   * FETCH_PIPE = 1 (decoupled-fetch core, cpu_m1b_top FETCH_DECOUPLED = 1): the fetch
//     port is pipelined: ibus_gnt accepts a request, ibus_ready is the in-order response
//     one cycle later (fast) or when the AXI bridge answers (slow, through
//     ibus_pipe2legacy, one in flight). With PIPE_B2B = 1 (memories without ECC
//     read-hold) a fast fetch can be granted every cycle; with ECC the old rule stays
//     (no new read while one of that memory's reads is returning).
//   * DATA_PIPE = 1 (M1B P2.0, with FETCH_PIPE): the data port is pipelined the same way:
//     dbus_gnt accepts, dbus_ready is the in-order response (reads and writes) one cycle
//     later (fast; a fast write is performed at the grant and acknowledged one cycle
//     later) or when the AXI bridge answers (slow, through dbus_pipe2legacy, one in
//     flight, its latched request on s_dbus_*). A fast grant waits for a slow access and
//     a slow grant waits for the fast response, so responses stay in order.
//   * FETCH_ROM_SPEC = 1: the ROM is read on every new fetch without waiting for
//     the address decode; the decode only decides whether the data is used.
// =============================================================================
`default_nettype none
module soc_mem_fastpath #(
    parameter [31:0]  ROM_BASE       = 32'h0000_0000,
    parameter [31:0]  ROM_MASK       = 32'hFFFF_C000,
    parameter [31:0]  SRAM_BASE      = 32'h2000_0000,
    parameter [31:0]  SRAM_MASK      = 32'hFFFE_0000,
    parameter integer READ_LATENCY   = 1,
    parameter         FETCH_REG      = 0,
    parameter         FETCH_ROM_SPEC = 1,
    parameter         FETCH_PIPE     = 0,
    parameter         PIPE_B2B       = 1,
    parameter         DATA_PIPE      = 0
) (
    input  wire        clk,
    input  wire        rst_n,

    // ---- CPU native bus (cpu_m1b_top) ----
    input  wire        ibus_req,
    input  wire [31:0] ibus_addr,
    output wire        ibus_ready,
    output wire [31:0] ibus_rdata,
    output wire        ibus_gnt,          // FETCH_PIPE: request accepted (legacy: = ibus_ready)
    input  wire        dbus_req,
    input  wire [31:0] dbus_addr,
    input  wire        dbus_we,
    input  wire [ 3:0] dbus_wstrb,
    input  wire [31:0] dbus_wdata,
    output wire        dbus_ready,
    output wire [31:0] dbus_rdata,
    output wire        dbus_gnt,          // DATA_PIPE: request accepted (legacy: = dbus_ready)
    // HSR-CPU-05 / HSR-MEM-04: error flag of the access completing this cycle (valid with
    // *_ready): an uncorrectable ECC word on the direct path, or the AXI path's error.
    output wire        ibus_err,
    output wire        dbus_err,

    // ---- slow path: native bus towards axil_bridge (address / data shared with the CPU side) ----
    output wire        s_ibus_req,
    output wire [31:0] s_ibus_addr,       // FETCH_PIPE: latched address (legacy: = ibus_addr)
    input  wire        s_ibus_ready,
    input  wire [31:0] s_ibus_rdata,
    input  wire        s_ibus_err,
    output wire        s_dbus_req,
    output wire [31:0] s_dbus_addr,       // DATA_PIPE: latched request (legacy: = dbus_*)
    output wire        s_dbus_we,
    output wire [ 3:0] s_dbus_wstrb,
    output wire [31:0] s_dbus_wdata,
    input  wire        s_dbus_ready,
    input  wire [31:0] s_dbus_rdata,
    input  wire        s_dbus_err,

    // ---- AXI entry: register bus from the two axi4_to_reg slaves ([0] ROM, [1] SRAM) ----
    input  wire [ 1:0] x_en,
    input  wire [63:0] x_addr,
    input  wire [ 7:0] x_wstrb,
    input  wire [63:0] x_wdata,
    output wire [63:0] x_rdata,
    output wire [ 1:0] x_err,
    output wire [ 1:0] x_busy,
    output wire [ 1:0] x_rhold,
    output wire [ 1:0] x_rerr,

    // ---- memory register bus ([0] ROM, [1] SRAM) ----
    output wire [ 1:0] m_en,
    output wire [63:0] m_addr,
    output wire [ 7:0] m_wstrb,
    output wire [63:0] m_wdata,
    input  wire [63:0] m_rdata,
    input  wire [ 1:0] m_err,
    input  wire [ 1:0] m_busy,
    input  wire [ 1:0] m_rhold,
    input  wire [ 1:0] m_rerr
);
    localparam LAT1 = (READ_LATENCY != 0);
    localparam PIPE = (FETCH_PIPE != 0) && LAT1 && (FETCH_REG == 0);
    localparam B2B  = PIPE && (PIPE_B2B != 0);
    localparam DPIPE = PIPE && (DATA_PIPE != 0);

    // ------------------------------------------------------------------ decode
    wire [1:0] i_hit = { (ibus_addr & SRAM_MASK) == SRAM_BASE, (ibus_addr & ROM_MASK) == ROM_BASE };
    wire [1:0] d_hit = { (dbus_addr & SRAM_MASK) == SRAM_BASE,
                         ((dbus_addr & ROM_MASK) == ROM_BASE) && !dbus_we };
    wire       i_fast = |i_hit;
    wire       d_fast = |d_hit;

    // ------------------------------------------------------------------- state
    reg        i_pend, d_pend;        // read issued, data returning (LAT1 only)
    reg        d_wpend;               // DATA_PIPE: fast write granted, acknowledge next cycle
    wire       ad_busy;               // DATA_PIPE: slow data access in flight
    reg        i_pmem, d_pmem;        // memory of the pending read
    reg [1:0]  x_pend;                // AXI-entry read returning
    reg        i_spec_q;              // ROM read issued for a fetch last cycle (used or not)
    reg        ia_v;                  // FETCH_REG: registered fetch request waiting to issue
    reg [31:0] ia_addr;
    reg [1:0]  ia_hit;

    // fetch request as seen by the arbiter
    wire        a_busy;                                                // FETCH_PIPE slow fetch in flight
    wire        i_idle     = PIPE ? (!a_busy && (B2B || !i_pend)) : (!i_pend && !ia_v);
    wire        i_new      = ibus_req && i_idle;                       // first cycle of a fetch
    wire        i_arb_v    = (FETCH_REG != 0) ? ia_v    : i_new;
    wire [1:0]  i_arb_hit  = (FETCH_REG != 0) ? ia_hit  : i_hit;
    wire [31:0] i_arb_addr = (FETCH_REG != 0) ? ia_addr : ibus_addr;
    wire        d_new      = DPIPE ? (dbus_req && d_fast && !ad_busy && (B2B || !d_pend))
                                   : (dbus_req && d_fast && !d_pend);

    // a memory is not free while one of its reads is still returning data
    // (B2B: memories without read-hold accept a new read every cycle)
    wire [1:0] returning;
    assign returning[0] = B2B ? 1'b0 : ((i_pend && !i_pmem) | (d_pend && !d_pmem) | x_pend[0] | i_spec_q);
    assign returning[1] = B2B ? 1'b0 : ((i_pend &&  i_pmem) | (d_pend &&  d_pmem) | x_pend[1]);
    wire [1:0] free = LAT1 ? (~returning & ~m_busy) : ~m_busy;

    // ------------------------------------------------------------- arbitration
    wire [1:0] d_want  = {2{d_new}} & d_hit;
    wire [1:0] d_grant = d_want & free & ~x_en;
    wire [1:0] i_want  = {2{i_arb_v}} & i_arb_hit;
    wire [1:0] i_grant = i_want & free & ~x_en & ~d_want;
    // speculative ROM read: issued without the fetch address decode
    wire       i_spec  = (FETCH_ROM_SPEC != 0) && (FETCH_REG == 0) && LAT1 &&
                         i_new && free[0] && !x_en[0] && !d_want[0];
    wire [1:0] i_issue = { i_grant[1], i_grant[0] | i_spec };

    genvar k;
    generate for (k = 0; k < 2; k = k + 1) begin : g_mem
        wire sel_xd = x_en[k] | d_want[k];                             // early select
        assign m_en[k]             = x_en[k] | d_grant[k] | i_issue[k];
        assign m_addr[k*32 +: 32]  = sel_xd ? (x_en[k] ? x_addr[k*32 +: 32] : dbus_addr) : i_arb_addr;
        assign m_wstrb[k*4 +: 4]   = x_en[k] ? x_wstrb[k*4 +: 4] : d_grant[k] ? dbus_wstrb : 4'h0;
        assign m_wdata[k*32 +: 32] = x_en[k] ? x_wdata[k*32 +: 32] : dbus_wdata;
        // AXI entry sees the memory directly; it may only start when nothing is returning
        assign x_rdata[k*32 +: 32] = m_rdata[k*32 +: 32];
        assign x_err[k]            = m_err[k] & x_en[k];
        assign x_rhold[k]          = m_rhold[k];
        assign x_rerr[k]           = m_rerr[k];
        assign x_busy[k]           = m_busy[k] | (LAT1 & (returning[k] & ~x_pend[k]));
    end endgenerate

    // ------------------------------------------------------------ CPU handshake
    wire       i_gnt      = |i_grant;
    wire       d_gnt      = |d_grant;
    wire       d_gnt_wr   = d_gnt &&  dbus_we;
    wire       d_gnt_rd   = d_gnt && !dbus_we;
    wire       i_rhold    = i_pmem ? m_rhold[1] : m_rhold[0];
    wire       d_rhold    = d_pmem ? m_rhold[1] : m_rhold[0];
    wire [31:0] i_pdata   = i_pmem ? m_rdata[63:32] : m_rdata[31:0];
    wire [31:0] d_pdata   = d_pmem ? m_rdata[63:32] : m_rdata[31:0];

    // FETCH_PIPE slow path: pipelined request -> held request towards the AXI bridge
    wire        a_gnt, a_rvalid, a_err;
    wire [31:0] a_rdata, a_saddr;
    wire        a_sreq;
    generate if (PIPE) begin : g_pipe_slow
        ibus_pipe2legacy u_slow (
            .clk(clk), .rst_n(rst_n),
            .m_req(ibus_req && !i_fast && !i_pend), .m_addr(ibus_addr), .m_gnt(a_gnt),
            .m_rvalid(a_rvalid), .m_rdata(a_rdata), .m_err(a_err),
            .s_req(a_sreq), .s_addr(a_saddr), .s_ready(s_ibus_ready), .s_rdata(s_ibus_rdata),
            .s_err(s_ibus_err));
        assign a_busy = a_sreq;
    end else begin : g_legacy_slow
        assign a_gnt = 1'b0; assign a_rvalid = 1'b0; assign a_err = 1'b0;
        assign a_rdata = 32'h0; assign a_saddr = 32'h0; assign a_sreq = 1'b0; assign a_busy = 1'b0;
    end endgenerate

    // DATA_PIPE slow path: pipelined data request -> held request towards the AXI bridge
    wire        ad_gnt, ad_rvalid, ad_err, ad_sreq, ad_swe;
    wire [31:0] ad_rdata, ad_saddr, ad_swdata;
    wire [ 3:0] ad_swstrb;
    generate if (DPIPE) begin : g_dpipe_slow
        dbus_pipe2legacy u_dslow (
            .clk(clk), .rst_n(rst_n),
            .m_req(dbus_req && !d_fast && !d_pend && !d_wpend), .m_addr(dbus_addr), .m_we(dbus_we),
            .m_be(dbus_wstrb), .m_wdata(dbus_wdata), .m_gnt(ad_gnt),
            .m_rvalid(ad_rvalid), .m_rdata(ad_rdata), .m_err(ad_err),
            .s_req(ad_sreq), .s_addr(ad_saddr), .s_we(ad_swe), .s_wstrb(ad_swstrb), .s_wdata(ad_swdata),
            .s_ready(s_dbus_ready), .s_rdata(s_dbus_rdata), .s_err(s_dbus_err));
        assign ad_busy = ad_sreq;
    end else begin : g_dlegacy_slow
        assign ad_gnt = 1'b0; assign ad_rvalid = 1'b0; assign ad_err = 1'b0; assign ad_rdata = 32'h0;
        assign ad_sreq = 1'b0; assign ad_swe = 1'b0; assign ad_saddr = 32'h0; assign ad_swdata = 32'h0;
        assign ad_swstrb = 4'h0; assign ad_busy = 1'b0;
    end endgenerate

    generate if (PIPE) begin : g_pipe
        // fast responses one cycle after the grant (ECC read-hold: one more); slow
        // responses from the adapter; the two never overlap (a fast grant waits for the
        // slow access, a slow grant waits for the fast response)
        assign ibus_gnt   = i_gnt | a_gnt;
        assign ibus_ready = i_pend ? !i_rhold : a_rvalid;
        assign ibus_rdata = i_pend ? i_pdata  : a_rdata;
        assign ibus_err   = i_pend ? (!i_rhold && (i_pmem ? m_rerr[1] : m_rerr[0])) : a_err;
        if (DPIPE) begin : g_dpipe
            assign dbus_gnt   = d_gnt | ad_gnt;
            assign dbus_ready = d_pend ? !d_rhold : (d_wpend | ad_rvalid);
            assign dbus_rdata = d_pend ? d_pdata  : ad_rdata;
            assign dbus_err   = d_pend ? (!d_rhold && (d_pmem ? m_rerr[1] : m_rerr[0])) : (!d_wpend && ad_err);
        end else begin : g_dlegacy
            assign dbus_gnt   = dbus_ready;
            assign dbus_ready = d_pend ? !d_rhold : (d_gnt_wr | s_dbus_ready);
            assign dbus_rdata = d_pend ? d_pdata  : s_dbus_rdata;
            assign dbus_err   = d_pend ? (!d_rhold && (d_pmem ? m_rerr[1] : m_rerr[0])) : (s_dbus_ready && s_dbus_err);
        end
    end else if (LAT1) begin : g_lat1
        // ready / data are chosen by registered state only (ibus_addr decode is late)
        assign ibus_gnt   = ibus_ready;
        assign ibus_ready = i_pend ? !i_rhold : s_ibus_ready;
        assign ibus_rdata = i_pend ? i_pdata  : s_ibus_rdata;
        assign dbus_gnt   = dbus_ready;
        assign dbus_ready = d_pend ? !d_rhold : (d_gnt_wr | s_dbus_ready);
        assign dbus_rdata = d_pend ? d_pdata  : s_dbus_rdata;
        assign ibus_err   = i_pend ? (!i_rhold && (i_pmem ? m_rerr[1] : m_rerr[0])) : (s_ibus_ready && s_ibus_err);
        assign dbus_err   = d_pend ? (!d_rhold && (d_pmem ? m_rerr[1] : m_rerr[0])) : (s_dbus_ready && s_dbus_err);
    end else begin : g_lat0
        assign ibus_gnt   = ibus_ready;
        assign ibus_ready = i_gnt | s_ibus_ready;
        assign ibus_rdata = i_gnt ? (i_grant[1] ? m_rdata[63:32] : m_rdata[31:0]) : s_ibus_rdata;
        assign dbus_gnt   = dbus_ready;
        assign dbus_ready = d_gnt | s_dbus_ready;
        assign dbus_rdata = d_gnt ? (d_grant[1] ? m_rdata[63:32] : m_rdata[31:0]) : s_dbus_rdata;
        assign ibus_err   = !i_gnt && s_ibus_ready && s_ibus_err;      // no ECC with combinational-read memories
        assign dbus_err   = !d_gnt && s_dbus_ready && s_dbus_err;
    end endgenerate

    // slow path: everything that is not a fast access
    assign s_ibus_req  = PIPE ? a_sreq  : (ibus_req && !i_fast);
    assign s_ibus_addr = PIPE ? a_saddr : ibus_addr;
    assign s_dbus_req   = DPIPE ? ad_sreq   : (dbus_req && !d_fast);
    assign s_dbus_addr  = DPIPE ? ad_saddr  : dbus_addr;
    assign s_dbus_we    = DPIPE ? ad_swe    : dbus_we;
    assign s_dbus_wstrb = DPIPE ? ad_swstrb : dbus_wstrb;
    assign s_dbus_wdata = DPIPE ? ad_swdata : dbus_wdata;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            i_pend <= 1'b0; d_pend <= 1'b0; i_pmem <= 1'b0; d_pmem <= 1'b0; d_wpend <= 1'b0;
            x_pend <= 2'b00; i_spec_q <= 1'b0;
            ia_v <= 1'b0; ia_addr <= 32'h0; ia_hit <= 2'b00;
        end else begin
            // fetch
            if (LAT1) begin
                if (i_gnt)                    begin i_pend <= 1'b1; i_pmem <= i_grant[1]; end
                else if (i_pend && !i_rhold)  i_pend <= 1'b0;
            end
            i_spec_q <= i_spec;
            if (FETCH_REG != 0) begin
                if (i_new && i_fast)          begin ia_v <= 1'b1; ia_addr <= ibus_addr; ia_hit <= i_hit; end
                else if (i_gnt)               ia_v <= 1'b0;
            end
            // data read
            if (LAT1) begin
                if (d_gnt_rd)                 begin d_pend <= 1'b1; d_pmem <= d_grant[1]; end
                else if (d_pend && !d_rhold)  d_pend <= 1'b0;
            end
            d_wpend <= DPIPE & d_gnt_wr;
            // AXI-entry read
            x_pend[0] <= LAT1 & ((x_en[0] & (x_wstrb[3:0] == 4'h0)) | (x_pend[0] & m_rhold[0]));
            x_pend[1] <= LAT1 & ((x_en[1] & (x_wstrb[7:4] == 4'h0)) | (x_pend[1] & m_rhold[1]));
        end
    end

`ifndef SYNTHESIS
    // one requester per memory per cycle
    always @(posedge clk) if (rst_n) begin
        if ((x_en[0] + d_grant[0] + i_issue[0]) > 1 || (x_en[1] + d_grant[1] + i_issue[1]) > 1) begin
            $display("FASTPATH_CHECK double grant at %0t", $time); $finish;
        end
    end
`endif
endmodule
`default_nettype wire
