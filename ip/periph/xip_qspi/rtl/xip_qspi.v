// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// xip_qspi.v -- QSPI NOR flash controller with execute-in-place
//
//   AXI4 read port   : memory-mapped flash window (XIP), for the I-cache line
//                      fills, uncached instruction fetch and data reads
//   APB4 port        : registers (regs/xip_qspi.json), direct command mode
//   side band        : xip_dmode_o (direct mode requested/active),
//                      xip_inv_o (1-cycle: flash contents/mapping may have
//                      changed; asserted in the cycle xip_dmode_o falls and
//                      when a configuration write is applied)
//   pins             : qspi_sck_o, qspi_cs_n_o, qspi_io_{o,oe,i}[3:0]
//                      (IO0=SI/D0, IO1=SO/D1, IO2=WP#/D2, IO3=HOLD#/RESET#/D3;
//                      IO2/IO3 are driven high when not used as data lanes)
// ---------------------------------------------------------------------------
`default_nettype none

module xip_qspi #(
    parameter integer IDW          = 4,
    parameter integer XIP_AW       = 24,             // 16 MB window
    parameter [31:0]  ILLEGAL_INSN = 32'h0000_0000,
    parameter integer FIFO_DEPTH   = 4,
    parameter         RST_EXIT     = 1'b1,
    parameter         LINE_CRC     = 0               // 1: per-line CRC-32C integrity check (ASIL B R4)
) (
    input  wire            clk,
    input  wire            rst_n,
    // APB4 registers
    input  wire            pclken,
    input  wire            psel,
    input  wire            penable,
    input  wire            pwrite,
    input  wire [11:0]     paddr,
    input  wire [31:0]     pwdata,
    input  wire [3:0]      pstrb,
    input  wire [2:0]      pprot,
    output wire [31:0]     prdata,
    output wire            pready,
    output wire            pslverr,
    // AXI4 memory port
    input  wire [IDW-1:0]  s_axi_awid,
    input  wire [31:0]     s_axi_awaddr,
    input  wire [7:0]      s_axi_awlen,
    input  wire [2:0]      s_axi_awsize,
    input  wire [1:0]      s_axi_awburst,
    input  wire            s_axi_awlock,
    input  wire [3:0]      s_axi_awcache,
    input  wire [2:0]      s_axi_awprot,
    input  wire            s_axi_awvalid,
    output wire            s_axi_awready,
    input  wire [31:0]     s_axi_wdata,
    input  wire [3:0]      s_axi_wstrb,
    input  wire            s_axi_wlast,
    input  wire            s_axi_wvalid,
    output wire            s_axi_wready,
    output wire [IDW-1:0]  s_axi_bid,
    output wire [1:0]      s_axi_bresp,
    output wire            s_axi_bvalid,
    input  wire            s_axi_bready,
    input  wire [IDW-1:0]  s_axi_arid,
    input  wire [31:0]     s_axi_araddr,
    input  wire [7:0]      s_axi_arlen,
    input  wire [2:0]      s_axi_arsize,
    input  wire [1:0]      s_axi_arburst,
    input  wire            s_axi_arlock,
    input  wire [3:0]      s_axi_arcache,
    input  wire [2:0]      s_axi_arprot,
    input  wire            s_axi_arvalid,
    output wire            s_axi_arready,
    output wire [IDW-1:0]  s_axi_rid,
    output wire [31:0]     s_axi_rdata,
    output wire [1:0]      s_axi_rresp,
    output wire            s_axi_rlast,
    output wire            s_axi_rvalid,
    input  wire            s_axi_rready,
    // side band / interrupt
    output wire            xip_dmode_o,
    output wire            xip_inv_o,
    output wire            xip_ierr_o,           // 1-cycle: a flash line failed its CRC twice (safety)  HSR: HSR-XIP-03
    input  wire            cfg_lock_i,           // 1: configuration and direct-mode registers write-protected (SYSCTL safety lock)  HSR: HSR-XIP-04
    output wire            irq_o,
    // QSPI pins
    output wire            qspi_sck_o,
    output wire            qspi_cs_n_o,
    output wire [3:0]      qspi_io_o,
    output wire [3:0]      qspi_io_oe,
    input  wire [3:0]      qspi_io_i
);

    // ------------------------------------------------------------ registers
    wire        ctrl_wr, clk_wr, xcfg_wr, xofs_wr, dctrl_wr, dcmd_wr;
    wire        r_xip_en, r_fetch_err, r_crc_en;
    wire [3:0]  r_csh;  wire [1:0] r_rxdly; wire [7:0] r_div;
    wire [7:0]  r_mode; wire r_cont; wire [4:0] r_dummy; wire r_mode_en, r_addr4;
    wire [1:0]  r_dl, r_al, r_cl; wire [7:0] r_cmd;
    wire [19:0] r_ofs;
    wire [15:0] hold_max, dto;
    wire        dm_req;
    wire [4:0]  dcmd_nclk; wire dcmd_keep; wire [1:0] dcmd_nbytes, dcmd_lanes, dcmd_type;
    wire [31:0] ddata_q, ddata_wd;
    wire        ddata_we, dm_req_clr;
    wire        ie_denter, ie_derr, ie_dto, ie_ddone;
    wire        is_denter, is_derr, is_dto, is_ddone;
    wire        ev_ddone, ev_dto, ev_denter, ev_derr;
    wire [31:0] cnt_cmd, cnt_pe, cnt_seq;
    wire        cnt_clr;
    wire [8:0]  status;
    wire        ie_crcerr, is_crcerr, crc_err_set, crc_retry_ok, a_crc_en;
    wire [31:0] crc_eaddr;
    reg  [31:0] cnt_crcerr, cnt_crcretry;

    xip_qspi_regs u_regs (
        .pclk(clk), .presetn(rst_n), .pclken(pclken),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .pstrb(pstrb), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .wprot_i(cfg_lock_i),
        .ctrl_wr(ctrl_wr), .ctrl_crc_en_q(r_crc_en), .ctrl_fetch_err_q(r_fetch_err), .ctrl_xip_en_q(r_xip_en),
        .status_crc_i(status[8]), .status_peunk_i(status[7]), .status_dreq_i(status[6]), .status_pend_i(status[5]),
        .status_dbusy_i(status[4]), .status_hold_i(status[3]), .status_pe_i(status[2]),
        .status_busy_i(status[1]), .status_dmode_i(status[0]),
        .clk_wr(clk_wr), .clk_csh_q(r_csh), .clk_rxdly_q(r_rxdly), .clk_div_q(r_div),
        .xcfg_wr(xcfg_wr), .xcfg_mode_q(r_mode), .xcfg_cont_q(r_cont), .xcfg_dummy_q(r_dummy),
        .xcfg_mode_en_q(r_mode_en), .xcfg_addr4_q(r_addr4), .xcfg_dlanes_q(r_dl),
        .xcfg_alanes_q(r_al), .xcfg_clanes_q(r_cl), .xcfg_cmd_q(r_cmd),
        .xofs_wr(xofs_wr), .xofs_ofs_q(r_ofs),
        .hold_max_q(hold_max),
        .dctrl_wr(dctrl_wr), .dctrl_req_q(dm_req),
        .dctrl_req_hwe(dm_req_clr), .dctrl_req_hwd(1'b0),
        .dcmd_wr(dcmd_wr), .dcmd_nclk_q(dcmd_nclk), .dcmd_keep_q(dcmd_keep),
        .dcmd_nbytes_q(dcmd_nbytes), .dcmd_lanes_q(dcmd_lanes), .dcmd_type_q(dcmd_type),
        .ddata_data_q(ddata_q), .ddata_data_hwe(ddata_we), .ddata_data_hwd(ddata_wd),
        .dto_timeout_q(dto),
        .int_en_crcerr_q(ie_crcerr), .int_stat_crcerr_q(is_crcerr), .int_stat_crcerr_set(crc_err_set),
        .cnt_crcerr_n_i(cnt_crcerr), .cnt_crcretry_n_i(cnt_crcretry), .crc_eaddr_addr_i(crc_eaddr),
        .int_en_denter_q(ie_denter), .int_en_derr_q(ie_derr), .int_en_dto_q(ie_dto), .int_en_ddone_q(ie_ddone),
        .int_stat_denter_q(is_denter), .int_stat_denter_set(ev_denter),
        .int_stat_derr_q(is_derr),     .int_stat_derr_set(ev_derr),
        .int_stat_dto_q(is_dto),       .int_stat_dto_set(ev_dto),
        .int_stat_ddone_q(is_ddone),   .int_stat_ddone_set(ev_ddone),
        .cnt_cmd_n_i(cnt_cmd), .cnt_pe_n_i(cnt_pe), .cnt_seq_n_i(cnt_seq),
        .cnt_clr_clr_pulse(cnt_clr)
    );

    assign irq_o = (is_crcerr & ie_crcerr) | (is_ddone & ie_ddone) | (is_dto & ie_dto) | (is_derr & ie_derr) | (is_denter & ie_denter);
    wire reg_access = pclken & psel & penable;

    // ------------------------------------------------------------ sequencer
    wire        a_xip_en, a_fetch_err, pend, dmode;
    wire [19:0] a_ofs;
    wire        fe_idle, wreq_valid, wreq_ready, wreq_first, rf_valid, rf_pop;
    wire [29:0] wreq_addr;
    wire [31:0] rf_data;

    xip_qspi_ctrl #(.FIFO_DEPTH(FIFO_DEPTH), .RST_EXIT(RST_EXIT)) u_ctrl (
        .clk(clk), .rst_n(rst_n),
        .ctrl_wr(ctrl_wr), .clk_wr(clk_wr), .xcfg_wr(xcfg_wr), .xofs_wr(xofs_wr),
        .r_xip_en(r_xip_en), .r_fetch_err(r_fetch_err), .r_crc_en(r_crc_en),
        .r_div(r_div), .r_rxdly(r_rxdly), .r_csh(r_csh),
        .r_cmd(r_cmd), .r_cl(r_cl), .r_al(r_al), .r_dl(r_dl),
        .r_addr4(r_addr4), .r_mode_en(r_mode_en), .r_cont(r_cont),
        .r_dummy(r_dummy), .r_mode(r_mode), .r_ofs(r_ofs),
        .hold_max(hold_max),
        .dm_req(dm_req), .dcmd_wr(dcmd_wr),
        .dcmd_type(dcmd_type), .dcmd_lanes(dcmd_lanes), .dcmd_nbytes(dcmd_nbytes),
        .dcmd_keep(dcmd_keep), .dcmd_nclk(dcmd_nclk), .ddata_q(ddata_q),
        .dto(dto), .reg_access(reg_access),
        .dm_req_clr(dm_req_clr), .ddata_we(ddata_we), .ddata_wd(ddata_wd),
        .ev_ddone(ev_ddone), .ev_dto(ev_dto), .ev_denter(ev_denter),
        .cnt_clr(cnt_clr), .cnt_cmd(cnt_cmd), .cnt_pe(cnt_pe), .cnt_seq(cnt_seq),
        .status(status[7:0]),
        .a_xip_en(a_xip_en), .a_fetch_err(a_fetch_err), .a_crc_en(a_crc_en), .a_ofs(a_ofs),
        .pend_o(pend), .dmode_o(dmode),
        .fe_idle(fe_idle), .wreq_valid(wreq_valid), .wreq_addr(wreq_addr), .wreq_first(wreq_first), .wreq_ready(wreq_ready),
        .rf_valid(rf_valid), .rf_data(rf_data), .rf_pop(rf_pop),
        .xip_dmode_o(xip_dmode_o), .xip_inv_o(xip_inv_o),
        .sck_o(qspi_sck_o), .cs_n_o(qspi_cs_n_o), .io_o(qspi_io_o), .io_oe(qspi_io_oe), .io_i(qspi_io_i)
    );

    assign xip_ierr_o = crc_err_set;
    assign status[8]  = (LINE_CRC != 0) && a_crc_en;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt_crcerr <= 32'h0; cnt_crcretry <= 32'h0;
        end else if (cnt_clr) begin
            cnt_crcerr <= 32'h0; cnt_crcretry <= 32'h0;
        end else begin
            if (crc_err_set)  cnt_crcerr   <= cnt_crcerr + 32'd1;
            if (crc_retry_ok) cnt_crcretry <= cnt_crcretry + 32'd1;
        end
    end

    // ------------------------------------------------------------ AXI port
    xip_qspi_axi #(.IDW(IDW), .AW(XIP_AW), .ILLEGAL_INSN(ILLEGAL_INSN), .LINE_CRC(LINE_CRC)) u_axi (
        .clk(clk), .rst_n(rst_n),
        .s_axi_arid(s_axi_arid), .s_axi_araddr(s_axi_araddr), .s_axi_arlen(s_axi_arlen),
        .s_axi_arsize(s_axi_arsize), .s_axi_arburst(s_axi_arburst), .s_axi_arprot(s_axi_arprot),
        .s_axi_arvalid(s_axi_arvalid), .s_axi_arready(s_axi_arready),
        .s_axi_rid(s_axi_rid), .s_axi_rdata(s_axi_rdata), .s_axi_rresp(s_axi_rresp),
        .s_axi_rlast(s_axi_rlast), .s_axi_rvalid(s_axi_rvalid), .s_axi_rready(s_axi_rready),
        .s_axi_awid(s_axi_awid), .s_axi_awvalid(s_axi_awvalid), .s_axi_awready(s_axi_awready),
        .s_axi_wlast(s_axi_wlast), .s_axi_wvalid(s_axi_wvalid), .s_axi_wready(s_axi_wready),
        .s_axi_bid(s_axi_bid), .s_axi_bresp(s_axi_bresp), .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .err_now(dmode | dm_req | !a_xip_en), .block_ar(pend),
        .fetch_err(a_fetch_err), .ofs(a_ofs),
        .fe_idle(fe_idle), .derr_set(ev_derr),
        .crc_en(a_crc_en), .lb_flush(dmode | dm_req | pend),
        .crc_err_set(crc_err_set), .crc_retry_ok(crc_retry_ok), .crc_eaddr(crc_eaddr),
        .wreq_valid(wreq_valid), .wreq_addr(wreq_addr), .wreq_first(wreq_first), .wreq_ready(wreq_ready),
        .rf_valid(rf_valid), .rf_data(rf_data), .rf_pop(rf_pop)
    );

endmodule

`default_nettype wire
