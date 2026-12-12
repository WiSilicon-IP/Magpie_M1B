// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// xip_qspi_ctrl.v -- QSPI sequencer of xip_qspi
//
//   * XIP read transfers: [CMD] ADDR [MODE] [DUMMY] DATA{word}...
//     - a transfer stays open after the last requested word (CS low, SCK
//       paused low) for up to HOLD.MAX cycles; a request for the next
//       sequential word resumes clocking with no command/address
//     - continuous-read ("performance enhance") mode: when XCFG.CONT=1 the
//       mode byte leaves the flash expecting an address directly, so later
//       transfers skip the command byte (pe_active)
//   * exit sequence: address of all ones + mode byte FFh, sent before direct
//     mode, before a configuration change and (blind, x4) before the first
//     transfer after reset (pe_unk). The blind sequence drives IO3..1=1 and
//     IO0=0 for 8 clocks, then all ones for 2: a flash in continuous mode
//     (3- or 4-byte address) sees a non-toggling mode byte and leaves it; a
//     flash in normal SPI mode sees command 00h (NOP)
//   * direct mode: software-driven TX/RX/DUMMY transfers of 1-4 bytes
//   * single clock domain; SCK = clk/(2*(DIV+1)); SPI mode 0. Each SCK clock
//     is an L phase (SCK=0, outputs change) and an H phase (SCK=1); inputs
//     are captured RXDLY clk cycles after the edge that raises SCK.
// ---------------------------------------------------------------------------
`default_nettype none

module xip_qspi_ctrl #(
    parameter integer FIFO_DEPTH = 4,          // RX word FIFO (power of 2, >= 2)
    parameter         RST_EXIT   = 1'b1        // send a blind exit sequence first after reset
) (
    input  wire        clk,
    input  wire        rst_n,

    // ---- register interface (from xip_qspi_regs) ----
    input  wire        ctrl_wr, clk_wr, xcfg_wr, xofs_wr,
    input  wire        r_xip_en, r_fetch_err, r_crc_en,
    input  wire [7:0]  r_div,
    input  wire [1:0]  r_rxdly,
    input  wire [3:0]  r_csh,
    input  wire [7:0]  r_cmd,
    input  wire [1:0]  r_cl, r_al, r_dl,
    input  wire        r_addr4, r_mode_en, r_cont,
    input  wire [4:0]  r_dummy,
    input  wire [7:0]  r_mode,
    input  wire [19:0] r_ofs,
    input  wire [15:0] hold_max,
    input  wire        dm_req,               // DCTRL.REQ
    input  wire        dcmd_wr,
    input  wire [1:0]  dcmd_type, dcmd_lanes, dcmd_nbytes,
    input  wire        dcmd_keep,
    input  wire [4:0]  dcmd_nclk,
    input  wire [31:0] ddata_q,
    input  wire [15:0] dto,
    input  wire        reg_access,           // any APB access to the block
    output reg         dm_req_clr,           // time-out: clear DCTRL.REQ
    output reg         ddata_we,
    output reg  [31:0] ddata_wd,
    output reg         ev_ddone, ev_dto, ev_denter,
    input  wire        cnt_clr,
    output reg  [31:0] cnt_cmd, cnt_pe, cnt_seq,
    output wire [7:0]  status,               // {PEUNK,DREQ,PEND,DBUSY,HOLD,PE,BUSY,DMODE}

    // ---- applied configuration (to the AXI front end) ----
    output reg         a_xip_en, a_fetch_err, a_crc_en,
    output reg  [19:0] a_ofs,
    output wire        pend_o,
    output wire        dmode_o,              // direct mode entered

    // ---- word requests from the AXI front end ----
    input  wire        fe_idle,              // no burst in progress
    input  wire        wreq_valid,
    input  wire [29:0] wreq_addr,            // flash word address
    input  wire        wreq_first,           // first beat of a burst (CNT_SEQ)
    output reg         wreq_ready,
    output wire        rf_valid,
    output wire [31:0] rf_data,
    input  wire        rf_pop,

    // ---- I-cache side band ----
    output reg         xip_dmode_o,
    output reg         xip_inv_o,

    // ---- QSPI pins ----
    output reg         sck_o,
    output reg         cs_n_o,
    output reg  [3:0]  io_o,
    output reg  [3:0]  io_oe,
    input  wire [3:0]  io_i
);

    // ------------------------------------------------------------------
    // encodings
    // ------------------------------------------------------------------
    localparam [2:0] ST_IDLE = 3'd0, ST_CSS = 3'd1, ST_L = 3'd2, ST_H = 3'd3,
                     ST_PAUSE = 3'd4, ST_DHOLD = 3'd5, ST_END = 3'd6;
    localparam [1:0] TT_XIP = 2'd0, TT_EXIT = 2'd1, TT_DIR = 2'd2;
    localparam [2:0] SG_CMD = 3'd0, SG_ADDR = 3'd1, SG_MODE = 3'd2, SG_DUMMY = 3'd3,
                     SG_DATA = 3'd4, SG_DTX = 3'd5, SG_DRX = 3'd6, SG_DDUM = 3'd7;
    localparam integer FAW = (FIFO_DEPTH > 1) ? $clog2(FIFO_DEPTH) : 1;

    function [1:0] lanes_eff;               // 0 = x1, 1 = x2, 2 = x4 (3 -> x4)
        input [1:0] l;
        lanes_eff = (l == 2'd3) ? 2'd2 : l;
    endfunction
    function [5:0] nclk_of;                 // clocks for nbits on lanes
        input [5:0] nbits;
        input [1:0] l;
        nclk_of = nbits >> lanes_eff(l);
    endfunction
    function [31:0] bswap;
        input [31:0] d;
        bswap = {d[7:0], d[15:8], d[23:16], d[31:24]};
    endfunction
    function seg_out;
        input [2:0] s;
        seg_out = (s == SG_CMD) || (s == SG_ADDR) || (s == SG_MODE) || (s == SG_DTX);
    endfunction
    function seg_in;
        input [2:0] s;
        seg_in = (s == SG_DATA) || (s == SG_DRX);
    endfunction

    // ------------------------------------------------------------------
    // state
    // ------------------------------------------------------------------
    reg [2:0]  st;
    reg [1:0]  tt;
    reg        blind;                        // exit sequence is the blind (x4/32-bit) one
    reg [2:0]  seg;
    reg [1:0]  slanes;
    reg [5:0]  sclk;                         // clocks left in segment (incl. current)
    reg [31:0] sr;
    reg [7:0]  cnt;                          // phase / CS timer
    reg [15:0] hc;                           // hold idle counter
    reg [29:0] nxt_addr;                     // next sequential word of the open stream
    reg        pe_active, pe_unk;
    reg        dmode, pend;
    reg        dbusy, dgo, dfin;
    reg [1:0]  op_type, op_lanes, op_nb;
    reg        op_keep;
    reg [4:0]  op_nclk;
    reg        dcmd_wr_d;

    // applied configuration
    reg [7:0]  a_div;
    reg [1:0]  a_rxdly;
    reg [3:0]  a_csh;
    reg [7:0]  a_cmd;
    reg [1:0]  a_cl, a_al, a_dl;
    reg        a_addr4, a_mode_en, a_cont;
    reg [4:0]  a_dummy;
    reg [7:0]  a_mode;

    assign pend_o  = pend;
    assign dmode_o = dmode;

    // ------------------------------------------------------------------
    // RX FIFO (words, little-endian byte order)
    // ------------------------------------------------------------------
    reg [31:0]  rf_mem [0:FIFO_DEPTH-1];
    reg [FAW-1:0] rf_wp, rf_rp;
    reg [FAW:0] rf_cnt;
    reg         rf_push;
    reg [31:0]  rf_wdata;
    assign rf_valid = (rf_cnt != 0);
    assign rf_data  = rf_mem[rf_rp];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rf_wp <= {FAW{1'b0}}; rf_rp <= {FAW{1'b0}}; rf_cnt <= {(FAW+1){1'b0}};
        end else begin
            if (rf_push) begin
                rf_wp <= rf_wp + 1'b1;
            end
            if (rf_pop && rf_valid) begin
                rf_rp <= rf_rp + 1'b1;
            end
            rf_cnt <= rf_cnt + (rf_push ? 1'b1 : 1'b0) - ((rf_pop && rf_valid) ? 1'b1 : 1'b0);
        end
    end
    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (k = 0; k < FIFO_DEPTH; k = k + 1) rf_mem[k] <= 32'h0;
        end else if (rf_push) begin
            rf_mem[rf_wp] <= rf_wdata;
        end
    end

    // words started but not yet pushed; credit for a new word
    reg  [2:0] pend_words;
    wire       credit_ok = ({1'b0, rf_cnt} + pend_words) < FIFO_DEPTH;

    // ------------------------------------------------------------------
    // capture pipeline: entry {lanes[1:0], last, dir}; go = L->H transition
    // ------------------------------------------------------------------
    reg        cap_go;                       // combinational: raising SCK this edge with an input bit
    reg  [3:0] cap_go_info;                  // {lanes, last, dir}
    reg  [2:0] cpv;                          // pipeline valid
    reg  [3:0] cpi [0:2];
    reg  [2:0] cap_outst;                    // captures not yet done
    wire       cap_now  = (a_rxdly == 2'd0) ? cap_go : cpv[a_rxdly - 2'd1];
    wire [3:0] cap_info = (a_rxdly == 2'd0) ? cap_go_info : cpi[a_rxdly - 2'd1];
    reg [31:0] rx_sr;
    wire [31:0] rx_new = (cap_info[3:2] == 2'd0) ? {rx_sr[30:0], io_i[1]}   :
                         (cap_info[3:2] == 2'd1) ? {rx_sr[29:0], io_i[1:0]} :
                                                   {rx_sr[27:0], io_i[3:0]};
    // direct RX result: byte 0 in [7:0]
    wire [31:0] rx_dir = bswap(rx_new << {(2'd3 - op_nb), 3'b000});

    // ------------------------------------------------------------------
    // segment loader helpers
    // ------------------------------------------------------------------
    wire [31:0] fa_byte = {wreq_addr, 2'b00};
    reg  [2:0]  ld_seg;  reg [1:0] ld_lanes; reg [5:0] ld_clk; reg [31:0] ld_sr;
    reg         ld_end;                      // no further segment: transfer ends

    // next segment after the current one (valid at the end of seg)
    always @* begin
        ld_seg = SG_DATA; ld_lanes = a_dl; ld_clk = nclk_of(6'd32, a_dl); ld_sr = 32'h0; ld_end = 1'b0;
        case (tt)
            TT_EXIT: begin
                if (seg == SG_ADDR) begin
                    ld_seg = SG_MODE; ld_lanes = blind ? 2'd2 : a_al;
                    ld_clk = nclk_of(6'd8, ld_lanes); ld_sr = 32'hFF00_0000;
                end else begin
                    ld_end = 1'b1;
                end
            end
            TT_XIP: begin
                case (seg)
                    SG_CMD: begin
                        ld_seg = SG_ADDR; ld_lanes = a_al;
                        ld_clk = nclk_of(a_addr4 ? 6'd32 : 6'd24, a_al);
                        ld_sr  = a_addr4 ? {nxt_addr, 2'b00} - 32'd4 : {nxt_addr[21:0] - 22'd1, 2'b00, 8'h00};
                    end
                    SG_ADDR: begin
                        if (a_mode_en) begin
                            ld_seg = SG_MODE; ld_lanes = a_al; ld_clk = nclk_of(6'd8, a_al); ld_sr = {a_mode, 24'h0};
                        end else if (a_dummy != 5'd0) begin
                            ld_seg = SG_DUMMY; ld_lanes = a_dl; ld_clk = {1'b0, a_dummy};
                        end
                    end
                    SG_MODE: begin
                        if (a_dummy != 5'd0) begin
                            ld_seg = SG_DUMMY; ld_lanes = a_dl; ld_clk = {1'b0, a_dummy};
                        end
                    end
                    default: ;                // DUMMY/DATA -> DATA
                endcase
            end
            default: ld_end = 1'b1;          // direct transfer: one segment
        endcase
    end

    // pad drive for a segment in its L phase
    reg [3:0] drv_o, drv_oe;
    reg [2:0] drv_seg; reg [1:0] drv_lanes; reg [31:0] drv_sr;
    always @* begin
        if (seg_out(drv_seg)) begin
            case (lanes_eff(drv_lanes))
                2'd0:    begin drv_oe = 4'b1101; drv_o = {2'b11, 1'b0, drv_sr[31]}; end
                2'd1:    begin drv_oe = 4'b1111; drv_o = {2'b11, drv_sr[31:30]}; end
                default: begin drv_oe = 4'b1111; drv_o = drv_sr[31:28]; end
            endcase
        end else begin
            if (lanes_eff(drv_lanes) == 2'd2) begin drv_oe = 4'b0000; drv_o = 4'b0000; end
            else                              begin drv_oe = 4'b1100; drv_o = 4'b1100; end
        end
    end

    // ------------------------------------------------------------------
    // main sequencer (next-state logic)
    // ------------------------------------------------------------------
    reg [2:0]  n_st;  reg [1:0] n_tt; reg n_blind;
    reg [2:0]  n_seg; reg [1:0] n_slanes; reg [5:0] n_sclk; reg [31:0] n_sr;
    reg [7:0]  n_cnt; reg [15:0] n_hc; reg [29:0] n_nxt;
    reg        n_pe_active, n_pe_unk, n_dmode, n_pend, n_dbusy, n_dgo, n_dfin;
    reg        n_sck, n_cs_n;
    reg        apply, word_start, inc_cmd, inc_pe, inc_seq;
    reg        dm_ack;

    wire       hold_expired = (hold_max != 16'hFFFF) && (hc >= hold_max);
    wire       dly_done     = (cnt == 8'd0);
    wire       is_last_clk  = (sclk == 6'd1);
    wire       seq_hit      = wreq_valid && (wreq_addr == nxt_addr);

    // first segment of a new XIP transfer (address taken from wreq_addr)
    reg [2:0]  xs_seg; reg [1:0] xs_lanes; reg [5:0] xs_clk; reg [31:0] xs_sr;
    always @* begin
        if (pe_active) begin
            xs_seg = SG_ADDR; xs_lanes = a_al;
            xs_clk = nclk_of(a_addr4 ? 6'd32 : 6'd24, a_al);
            xs_sr  = a_addr4 ? fa_byte : {fa_byte[23:0], 8'h00};
        end else begin
            xs_seg = SG_CMD; xs_lanes = a_cl; xs_clk = nclk_of(6'd8, a_cl); xs_sr = {a_cmd, 24'h0};
        end
    end

    always @* begin
        n_st = st; n_tt = tt; n_blind = blind;
        n_seg = seg; n_slanes = slanes; n_sclk = sclk; n_sr = sr;
        n_cnt = cnt; n_hc = hc; n_nxt = nxt_addr;
        n_pe_active = pe_active; n_pe_unk = pe_unk; n_dmode = dmode;
        n_pend = pend | ctrl_wr | clk_wr | xcfg_wr | xofs_wr;
        n_dbusy = dbusy; n_dgo = dgo; n_dfin = dfin;
        n_sck = sck_o; n_cs_n = cs_n_o;
        apply = 1'b0; word_start = 1'b0; inc_cmd = 1'b0; inc_pe = 1'b0; inc_seq = 1'b0;
        dm_ack = 1'b0;
        cap_go = 1'b0; cap_go_info = 4'h0;
        wreq_ready = 1'b0;

        // direct transfer start request (fields latched one cycle after the write)
        if (dcmd_wr_d && dmode && !dbusy) begin
            n_dgo = 1'b1; n_dbusy = 1'b1;
        end

        case (st)
            // ---------------------------------------------------------- CS high
            ST_IDLE: begin
                if (cnt != 8'd0) begin
                    n_cnt = cnt - 8'd1;                         // CS high time
                end else if (wreq_valid && !dmode && credit_ok) begin
                    n_cs_n = 1'b0; n_st = ST_CSS; n_cnt = {4'h0, a_csh};
                    if (pe_unk) begin                           // blind exit first
                        n_tt = TT_EXIT; n_blind = 1'b1;
                        n_seg = SG_ADDR; n_slanes = 2'd2; n_sclk = 6'd8; n_sr = 32'hEEEE_EEEE;
                    end else begin
                        n_tt = TT_XIP; n_blind = 1'b0;
                        n_seg = xs_seg; n_slanes = xs_lanes; n_sclk = xs_clk; n_sr = xs_sr;
                        n_nxt = wreq_addr + 30'd1;
                        wreq_ready = 1'b1; word_start = 1'b1;
                        inc_cmd = !pe_active; inc_pe = pe_active;
                    end
                end else if (dmode && dgo) begin
                    n_cs_n = 1'b0; n_st = ST_CSS; n_cnt = {4'h0, a_csh};
                    n_tt = TT_DIR; n_dgo = 1'b0;
                    n_seg = (op_type == 2'd0) ? SG_DTX : (op_type == 2'd1) ? SG_DRX : SG_DDUM;
                    n_slanes = op_lanes;
                    n_sclk = (op_type == 2'd2) ? ((op_nclk == 5'd0) ? 6'd32 : {1'b0, op_nclk})
                                               : nclk_of({({1'b0, op_nb} + 3'd1), 3'b000}, op_lanes);
                    n_sr = bswap(ddata_q);
                end else if (dm_req && !dmode && fe_idle) begin
                    if (pe_active || pe_unk) begin
                        n_cs_n = 1'b0; n_st = ST_CSS; n_cnt = {4'h0, a_csh};
                        n_tt = TT_EXIT; n_blind = pe_unk;
                        n_seg = SG_ADDR;
                        n_slanes = pe_unk ? 2'd2 : a_al;
                        n_sclk = pe_unk ? 6'd8 : nclk_of(a_addr4 ? 6'd32 : 6'd24, a_al);
                        n_sr = pe_unk ? 32'hEEEE_EEEE : 32'hFFFF_FFFF;
                    end else begin
                        n_dmode = 1'b1; dm_ack = 1'b1;
                    end
                end else if (!dm_req && dmode && !dbusy) begin
                    n_dmode = 1'b0;
                end else if (pend && fe_idle) begin
                    if (pe_active) begin                        // leave continuous mode with the old format
                        n_cs_n = 1'b0; n_st = ST_CSS; n_cnt = {4'h0, a_csh};
                        n_tt = TT_EXIT; n_blind = 1'b0;
                        n_seg = SG_ADDR; n_slanes = a_al;
                        n_sclk = nclk_of(a_addr4 ? 6'd32 : 6'd24, a_al);
                        n_sr = 32'hFFFF_FFFF;
                    end else begin
                        apply = 1'b1; n_pend = ctrl_wr | clk_wr | xcfg_wr | xofs_wr;
                    end
                end
            end
            // ---------------------------------------------------------- CS setup
            ST_CSS: begin
                if (cnt != 8'd0) n_cnt = cnt - 8'd1;
                else begin n_st = ST_L; n_cnt = a_div; end
            end
            // ---------------------------------------------------------- SCK low
            ST_L: begin
                if (!dly_done) n_cnt = cnt - 8'd1;
                else begin
                    n_st = ST_H; n_sck = 1'b1; n_cnt = a_div;
                    if (seg_in(seg)) begin
                        cap_go = 1'b1; cap_go_info = {slanes, is_last_clk, (seg == SG_DRX)};
                    end
                end
            end
            // ---------------------------------------------------------- SCK high
            ST_H: begin
                if (!dly_done) n_cnt = cnt - 8'd1;
                else begin
                    n_sck = 1'b0; n_cnt = a_div;
                    if (!is_last_clk) begin
                        n_st = ST_L; n_sclk = sclk - 6'd1;
                        n_sr = sr << (6'd1 << lanes_eff(slanes));
                    end else if (seg == SG_DATA) begin
                        if (seq_hit && credit_ok) begin        // stream on
                            n_st = ST_L; n_sclk = nclk_of(6'd32, a_dl);
                            n_nxt = nxt_addr + 30'd1; wreq_ready = 1'b1; word_start = 1'b1; inc_seq = wreq_first;
                        end else begin
                            n_st = ST_PAUSE; n_hc = 16'h0;
                        end
                    end else if (tt == TT_DIR) begin
                        n_dfin = 1'b1;
                        n_st = op_keep ? ST_DHOLD : ST_END;
                    end else if (ld_end) begin                 // exit sequence done
                        n_st = ST_END; n_pe_active = 1'b0; n_pe_unk = 1'b0;
                    end else begin
                        if (seg == SG_MODE && tt == TT_XIP && a_cont) n_pe_active = 1'b1;
                        n_st = ST_L; n_seg = ld_seg; n_slanes = ld_lanes; n_sclk = ld_clk; n_sr = ld_sr;
                    end
                end
            end
            // ---------------------------------------------------------- XIP stream held open
            ST_PAUSE: begin
                n_hc = (hc == 16'hFFFF) ? hc : hc + 16'd1;
                if (wreq_valid) begin
                    if (seq_hit) begin
                        if (credit_ok) begin
                            n_st = ST_L; n_cnt = a_div; n_sclk = nclk_of(6'd32, a_dl);
                            n_nxt = nxt_addr + 30'd1; wreq_ready = 1'b1; word_start = 1'b1; inc_seq = wreq_first;
                        end
                    end else begin
                        n_st = ST_END;                          // not sequential: re-address
                    end
                end else if (dm_req || pend || hold_expired) begin
                    n_st = ST_END;
                end
            end
            // ---------------------------------------------------------- direct, CS kept
            ST_DHOLD: begin
                if (dgo) begin
                    n_tt = TT_DIR; n_dgo = 1'b0; n_st = ST_L; n_cnt = a_div;
                    n_seg = (op_type == 2'd0) ? SG_DTX : (op_type == 2'd1) ? SG_DRX : SG_DDUM;
                    n_slanes = op_lanes;
                    n_sclk = (op_type == 2'd2) ? ((op_nclk == 5'd0) ? 6'd32 : {1'b0, op_nclk})
                                               : nclk_of({({1'b0, op_nb} + 3'd1), 3'b000}, op_lanes);
                    n_sr = bswap(ddata_q);
                end else if (!dm_req) begin
                    n_st = ST_END;
                end
            end
            // ---------------------------------------------------------- close
            ST_END: begin
                if (cap_outst == 3'd0 && !cap_now) begin
                    n_cs_n = 1'b1; n_st = ST_IDLE; n_cnt = {4'h0, a_csh};
                end
            end
            default: n_st = ST_IDLE;
        endcase

        // direct transfer completion: after the last capture
        if (dfin && cap_outst == 3'd0 && !cap_now) begin
            n_dfin = 1'b0; n_dbusy = 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // registers
    // ------------------------------------------------------------------
    // pad drive: recomputed whenever the next state is an L phase
    always @* begin
        drv_seg = n_seg; drv_lanes = (n_seg == SG_DUMMY) ? a_dl : n_slanes; drv_sr = n_sr;
    end

    reg [9:0]  dto_pre;
    reg [15:0] dto_cnt;
    reg        dmo_n;
    always @* dmo_n = n_dmode | dm_req;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= ST_IDLE; tt <= TT_XIP; blind <= 1'b0;
            seg <= SG_CMD; slanes <= 2'd0; sclk <= 6'd0; sr <= 32'h0;
            cnt <= 8'd0; hc <= 16'h0; nxt_addr <= 30'h0;
            pe_active <= 1'b0; pe_unk <= RST_EXIT; dmode <= 1'b0; pend <= 1'b0;
            dbusy <= 1'b0; dgo <= 1'b0; dfin <= 1'b0;
            op_type <= 2'd0; op_lanes <= 2'd0; op_nb <= 2'd0; op_keep <= 1'b0; op_nclk <= 5'd0;
            dcmd_wr_d <= 1'b0;
            sck_o <= 1'b0; cs_n_o <= 1'b1; io_o <= 4'b1100; io_oe <= 4'b1101;
            a_xip_en <= 1'b1; a_fetch_err <= 1'b0; a_crc_en <= 1'b0; a_ofs <= 20'h0;
            a_div <= 8'd4; a_rxdly <= 2'd0; a_csh <= 4'd3;
            a_cmd <= 8'h03; a_cl <= 2'd0; a_al <= 2'd0; a_dl <= 2'd0;
            a_addr4 <= 1'b1; a_mode_en <= 1'b0; a_cont <= 1'b0; a_dummy <= 5'd0; a_mode <= 8'hA5;
            pend_words <= 3'd0; rx_sr <= 32'h0;
            cpv <= 3'b000; cpi[0] <= 4'h0; cpi[1] <= 4'h0; cpi[2] <= 4'h0; cap_outst <= 3'd0;
            rf_push <= 1'b0; rf_wdata <= 32'h0;
            ddata_we <= 1'b0; ddata_wd <= 32'h0;
            ev_ddone <= 1'b0; ev_dto <= 1'b0; ev_denter <= 1'b0; dm_req_clr <= 1'b0;
            cnt_cmd <= 32'h0; cnt_pe <= 32'h0; cnt_seq <= 32'h0;
            xip_dmode_o <= 1'b0; xip_inv_o <= 1'b0;
            dto_pre <= 10'h0; dto_cnt <= 16'h0;
        end else begin
            st <= n_st; tt <= n_tt; blind <= n_blind;
            seg <= n_seg; slanes <= n_slanes; sclk <= n_sclk; sr <= n_sr;
            cnt <= n_cnt; hc <= n_hc; nxt_addr <= n_nxt;
            pe_active <= n_pe_active; pe_unk <= n_pe_unk; dmode <= n_dmode; pend <= n_pend;
            dbusy <= n_dbusy; dgo <= n_dgo; dfin <= n_dfin;
            dcmd_wr_d <= dcmd_wr;
            if (dcmd_wr_d && dmode && !dbusy) begin
                op_type <= dcmd_type; op_lanes <= dcmd_lanes; op_nb <= dcmd_nbytes;
                op_keep <= dcmd_keep; op_nclk <= dcmd_nclk;
            end
            sck_o <= n_sck; cs_n_o <= n_cs_n;
            if (n_cs_n) begin
                io_o <= 4'b1100; io_oe <= 4'b1101;
            end else if (n_st == ST_L) begin
                io_o <= drv_o; io_oe <= drv_oe;
            end
            if (apply) begin
                a_xip_en <= r_xip_en; a_fetch_err <= r_fetch_err; a_crc_en <= r_crc_en; a_ofs <= r_ofs;
                a_div <= r_div; a_rxdly <= r_rxdly; a_csh <= r_csh;
                a_cmd <= r_cmd; a_cl <= r_cl; a_al <= r_al; a_dl <= r_dl;
                a_addr4 <= r_addr4; a_mode_en <= r_mode_en; a_cont <= r_cont;
                a_dummy <= r_dummy; a_mode <= r_mode;
            end

            // capture pipeline
            cpv    <= {cpv[1:0], cap_go};
            cpi[0] <= cap_go_info; cpi[1] <= cpi[0]; cpi[2] <= cpi[1];
            cap_outst <= cap_outst + (cap_go ? 3'd1 : 3'd0) - (cap_now ? 3'd1 : 3'd0);
            rf_push <= 1'b0; ddata_we <= 1'b0;
            if (cap_now) begin
                rx_sr <= rx_new;
                if (cap_info[1]) begin                       // last bit of a word / op
                    if (!cap_info[0]) begin rf_push <= 1'b1; rf_wdata <= bswap(rx_new); end
                    else              begin ddata_we <= 1'b1; ddata_wd <= rx_dir; end
                end
            end
            pend_words <= pend_words + (word_start ? 3'd1 : 3'd0)
                                     - ((cap_now && cap_info[1] && !cap_info[0]) ? 3'd1 : 3'd0);

            // events
            ev_ddone  <= dfin && !n_dfin;
            ev_denter <= dm_ack;
            // counters
            if (cnt_clr) begin
                cnt_cmd <= 32'h0; cnt_pe <= 32'h0; cnt_seq <= 32'h0;
            end else begin
                if (inc_cmd) cnt_cmd <= cnt_cmd + 32'd1;
                if (inc_pe)  cnt_pe  <= cnt_pe  + 32'd1;
                if (inc_seq) cnt_seq <= cnt_seq + 32'd1;
            end
            // I-cache side band: inv in the cycle xip_dmode_o falls, or on apply
            xip_dmode_o <= dmo_n;
            xip_inv_o   <= (xip_dmode_o && !dmo_n) || apply;

            // direct-mode time-out (inactivity)
            ev_dto <= 1'b0; dm_req_clr <= 1'b0;
            if (!dmode || reg_access || dto == 16'h0 || dbusy) begin
                dto_pre <= 10'h0; dto_cnt <= 16'h0;
            end else begin
                dto_pre <= dto_pre + 10'd1;
                if (dto_pre == 10'h3FF) begin
                    if (dto_cnt + 16'd1 >= dto) begin
                        if (dm_req && !dm_req_clr) begin dm_req_clr <= 1'b1; ev_dto <= 1'b1; end
                    end else begin
                        dto_cnt <= dto_cnt + 16'd1;
                    end
                end
            end
        end
    end

    assign status = {pe_unk, (dm_req && !dmode), pend, dbusy, (st == ST_PAUSE),
                     pe_active, !cs_n_o, dmode};

endmodule

`default_nettype wire
