// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// apb_uart -- APB4 UART, clean-room design.
//   16x oversampling, 5-8 data bits, optional even/odd parity, 1/2 stop bits,
//   16-entry TX and RX FIFOs, threshold / RX-timeout / error interrupts.
//   Register map: regs/apb_uart.yaml (block generated into apb_uart_regs.v).
//   Single clock domain (PCLK). uart_rx_i is synchronized internally.
// ---------------------------------------------------------------------------
`default_nettype none
module apb_uart (
    input  wire        pclk,
    input  wire        presetn,
    input  wire        pclken,     // APB clock enable (PCLKEN); tie 1 if unused
    // APB4 slave
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    input  wire [3:0]  pstrb,
    input  wire [2:0]  pprot,      // accepted, not checked
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,
    // serial line
    output wire        uart_tx_o,
    input  wire        uart_rx_i,
    // interrupt (active high, level)
    output wire        irq_o
);
    localparam integer DEPTH = 16;   // register map level fields are 5 bits wide
    localparam [5:0]   RXTO_BITS = 6'd32;

    // ---------------- register block ----------------
    wire        txdata_wr;
    wire [7:0]  txdata_data_pulse;
    wire        rxdata_rd;
    wire        ctrl_loop, ctrl_stop2, ctrl_parodd, ctrl_paren, ctrl_rxen, ctrl_txen;
    wire [1:0]  ctrl_dbits;
    wire [15:0] baud_div;
    wire        rxflush, txflush;
    wire [3:0]  rxthr, txthr;
    wire        ie_txovr, ie_ferr, ie_perr, ie_rxovr, ie_rxto, ie_rxthr, ie_txthr;
    wire        is_txovr, is_ferr, is_perr, is_rxovr, is_rxto;
    wire        set_txovr, set_ferr, set_perr, set_rxovr, set_rxto;

    wire [4:0]  txlvl, rxlvl;
    wire        txfull, txempty, rxfull, rxempty;
    wire [9:0]  rxf_rdata;          // {perr, ferr, data}
    reg         tx_busy, rx_busy;
    wire        lvl_rxthr = (rxlvl > {1'b0, rxthr});
    wire        lvl_txthr = (txlvl <= {1'b0, txthr});

    apb_uart_regs u_regs (
        .pclk(pclk), .presetn(presetn), .pclken(pclken),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .pstrb(pstrb), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .txdata_wr(txdata_wr), .txdata_data_pulse(txdata_data_pulse),
        .rxdata_rd(rxdata_rd),
        .rxdata_empty_i(rxempty), .rxdata_perr_i(rxf_rdata[9] & ~rxempty),
        .rxdata_ferr_i(rxf_rdata[8] & ~rxempty), .rxdata_data_i(rxf_rdata[7:0] & {8{~rxempty}}),
        .status_rxlvl_i(rxlvl), .status_txlvl_i(txlvl),
        .status_rxbusy_i(rx_busy), .status_txbusy_i(tx_busy | ~txempty),
        .status_rxempty_i(rxempty), .status_rxfull_i(rxfull),
        .status_txempty_i(txempty), .status_txfull_i(txfull),
        .ctrl_loop_q(ctrl_loop), .ctrl_stop2_q(ctrl_stop2), .ctrl_parodd_q(ctrl_parodd),
        .ctrl_paren_q(ctrl_paren), .ctrl_dbits_q(ctrl_dbits), .ctrl_rxen_q(ctrl_rxen),
        .ctrl_txen_q(ctrl_txen),
        .baud_div_q(baud_div),
        .fifoctrl_rxflush_pulse(rxflush), .fifoctrl_txflush_pulse(txflush),
        .fifoctrl_rxthr_q(rxthr), .fifoctrl_txthr_q(txthr),
        .ie_txovr_q(ie_txovr), .ie_ferr_q(ie_ferr), .ie_perr_q(ie_perr), .ie_rxovr_q(ie_rxovr),
        .ie_rxto_q(ie_rxto), .ie_rxthr_q(ie_rxthr), .ie_txthr_q(ie_txthr),
        .is_txovr_q(is_txovr), .is_txovr_set(set_txovr),
        .is_ferr_q(is_ferr),   .is_ferr_set(set_ferr),
        .is_perr_q(is_perr),   .is_perr_set(set_perr),
        .is_rxovr_q(is_rxovr), .is_rxovr_set(set_rxovr),
        .is_rxto_q(is_rxto),   .is_rxto_set(set_rxto),
        .is_rxthr_i(lvl_rxthr), .is_txthr_i(lvl_txthr)
    );

    assign irq_o = (is_txovr & ie_txovr) | (is_ferr & ie_ferr) | (is_perr & ie_perr) |
                   (is_rxovr & ie_rxovr) | (is_rxto & ie_rxto) |
                   (lvl_rxthr & ie_rxthr) | (lvl_txthr & ie_txthr);

    // ---------------- 16x baud tick ----------------
    reg [15:0] bcnt;
    reg        tick;
    always @(posedge pclk or negedge presetn)
        if (!presetn) begin
            bcnt <= 16'd0;
            tick <= 1'b0;
        end else if (bcnt == 16'd0) begin
            bcnt <= baud_div;
            tick <= 1'b1;
        end else begin
            bcnt <= bcnt - 16'd1;
            tick <= 1'b0;
        end

    // ---------------- TX FIFO ----------------
    wire [7:0] txf_rdata;
    reg        txf_pop;
    assign set_txovr = txdata_wr & txfull;

    magpie_fifo #(.W(8), .DEPTH(DEPTH)) u_txf (
        .clk(pclk), .rst_n(presetn), .flush(txflush),
        .push(txdata_wr), .wdata(txdata_data_pulse), .pop(txf_pop), .rdata(txf_rdata),
        .full(txfull), .empty(txempty), .level(txlvl)
    );

    // ---------------- transmitter ----------------
    // frame shifted LSB first: start(0), data, [parity], stop(1)[, stop(1)]
    reg [11:0] tx_sh;
    reg [3:0]  tx_nbits;     // bits remaining in frame
    reg [3:0]  tx_sub;       // 16x sub-bit counter
    reg        tx_line;

    wire [3:0] nd       = {2'b00, ctrl_dbits} + 4'd5;
    wire [7:0] dmask    = 8'hFF >> (4'd8 - nd);
    wire [7:0] tx_data  = txf_rdata & dmask;
    wire       tx_par   = (^tx_data) ^ ctrl_parodd;
    reg  [11:0] tx_frame;
    always @(*) begin
        // start + data (zero-extended) then parity/stop placed after nd bits
        tx_frame = {3'b111, 1'b1, tx_data, 1'b0} | (12'hFFF << (nd + 4'd1));
        if (ctrl_paren)
            tx_frame[nd + 4'd1] = tx_par;
    end
    wire [3:0] tx_len = 4'd1 + nd + {3'b000, ctrl_paren} + 4'd1 + {3'b000, ctrl_stop2};

    always @(posedge pclk or negedge presetn)
        if (!presetn) begin
            tx_busy  <= 1'b0;
            tx_sh    <= 12'hFFF;
            tx_nbits <= 4'd0;
            tx_sub   <= 4'd0;
            tx_line  <= 1'b1;
            txf_pop  <= 1'b0;
        end else begin
            txf_pop <= 1'b0;
            if (!tx_busy) begin
                tx_line <= 1'b1;
                if (ctrl_txen && !txempty && tick && !txf_pop) begin
                    tx_busy  <= 1'b1;
                    tx_sh    <= tx_frame;
                    tx_nbits <= tx_len;
                    tx_sub   <= 4'd0;
                    txf_pop  <= 1'b1;
                end
            end else if (tick) begin
                if (tx_sub == 4'd0) begin
                    tx_line <= tx_sh[0];         // drive next bit for 16 ticks
                    tx_sh   <= {1'b1, tx_sh[11:1]};
                end
                tx_sub <= tx_sub + 4'd1;
                if (tx_sub == 4'd15) begin
                    tx_nbits <= tx_nbits - 4'd1;
                    if (tx_nbits == 4'd1)
                        tx_busy <= 1'b0;
                end
            end
        end

    assign uart_tx_o = ctrl_loop ? 1'b1 : tx_line;

    // ---------------- receiver ----------------
    wire rx_pin;
    magpie_sync2 #(.W(1), .RESET(1'b1)) u_rxsync (
        .clk(pclk), .rst_n(presetn), .d(uart_rx_i), .q(rx_pin));
    wire rxd = ctrl_loop ? tx_line : rx_pin;

    localparam [2:0] R_IDLE = 3'd0, R_START = 3'd1, R_DATA = 3'd2, R_PAR = 3'd3, R_STOP = 3'd4;
    reg [2:0] rst_q;
    reg [3:0] rx_sub;
    reg [3:0] rx_cnt;
    reg [7:0] rx_sh;
    reg       rx_parerr;
    reg       rx_armed;      // line seen high since last frame (blocks re-trigger after FERR/break)
    reg       rxf_push;
    reg [9:0] rxf_wdata;

    always @(posedge pclk or negedge presetn)
        if (!presetn) begin
            rst_q     <= R_IDLE;
            rx_sub    <= 4'd0;
            rx_cnt    <= 4'd0;
            rx_sh     <= 8'd0;
            rx_parerr <= 1'b0;
            rx_armed  <= 1'b0;
            rx_busy   <= 1'b0;
            rxf_push  <= 1'b0;
            rxf_wdata <= 10'd0;
        end else begin
            rxf_push <= 1'b0;
            if (!ctrl_rxen) begin
                rst_q   <= R_IDLE;
                rx_armed <= 1'b0;
                rx_busy <= 1'b0;
            end else if (tick) begin
                rx_sub <= rx_sub + 4'd1;
                case (rst_q)
                R_IDLE: if (rxd) begin
                    rx_armed <= 1'b1;
                end else if (rx_armed) begin
                    rx_armed <= 1'b0;
                    rst_q   <= R_START;
                    rx_sub  <= 4'd1;
                    rx_busy <= 1'b1;
                end
                R_START: if (rx_sub == 4'd7) begin        // middle of start bit
                    if (rxd) begin                       // glitch: back to idle
                        rst_q   <= R_IDLE;
                        rx_busy <= 1'b0;
                    end else begin
                        rst_q  <= R_DATA;
                        rx_sub <= 4'd8;
                        rx_cnt <= 4'd0;
                        rx_parerr <= ctrl_parodd;        // running parity seed
                    end
                end
                R_DATA: if (rx_sub == 4'd7) begin
                    rx_sh     <= {rxd, rx_sh[7:1]};
                    rx_parerr <= rx_parerr ^ rxd;
                    rx_cnt    <= rx_cnt + 4'd1;
                    if (rx_cnt + 4'd1 == nd)
                        rst_q <= ctrl_paren ? R_PAR : R_STOP;
                end
                R_PAR: if (rx_sub == 4'd7) begin
                    rx_parerr <= rx_parerr ^ rxd;
                    rst_q     <= R_STOP;
                end
                R_STOP: if (rx_sub == 4'd7) begin
                    rst_q     <= R_IDLE;
                    rx_busy   <= 1'b0;
                    rxf_push  <= 1'b1;
                    // align LSB-first shift to bit 0 for nd < 8
                    rxf_wdata <= {ctrl_paren & rx_parerr, ~rxd, (rx_sh >> (4'd8 - nd))};
                end
                default: rst_q <= R_IDLE;
                endcase
            end
        end

    // ---------------- RX FIFO ----------------
    magpie_fifo #(.W(10), .DEPTH(DEPTH)) u_rxf (
        .clk(pclk), .rst_n(presetn), .flush(rxflush),
        .push(rxf_push), .wdata(rxf_wdata), .pop(rxdata_rd), .rdata(rxf_rdata),
        .full(rxfull), .empty(rxempty), .level(rxlvl)
    );
    assign set_rxovr = rxf_push & rxfull;
    assign set_ferr  = rxf_push & rxf_wdata[8];
    assign set_perr  = rxf_push & rxf_wdata[9];

    // ---------------- RX timeout: FIFO non-empty, idle line, no reads -------
    reg [3:0] to_sub;
    reg [5:0] to_bits;
    reg       to_fired;
    always @(posedge pclk or negedge presetn)
        if (!presetn) begin
            to_sub   <= 4'd0;
            to_bits  <= 6'd0;
            to_fired <= 1'b0;
        end else if (rxempty || rx_busy || rxf_push || rxdata_rd) begin
            to_sub   <= 4'd0;
            to_bits  <= 6'd0;
            to_fired <= 1'b0;
        end else if (tick && !to_fired) begin
            to_sub <= to_sub + 4'd1;
            if (to_sub == 4'd15) begin
                to_bits <= to_bits + 6'd1;
                if (to_bits + 6'd1 == RXTO_BITS)
                    to_fired <= 1'b1;
            end
        end
    assign set_rxto = tick && !to_fired && (to_sub == 4'd15) && (to_bits + 6'd1 == RXTO_BITS) &&
                      !(rxempty || rx_busy || rxf_push || rxdata_rd);

endmodule
`default_nettype wire
