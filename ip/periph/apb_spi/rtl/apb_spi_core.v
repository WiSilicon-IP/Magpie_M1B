// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// apb_spi_core : SPI shift engine, master + slave (Magpie_M1A, clean-room)
//
//   * Everything runs on pclk.  Master SCK = pclk / (2*(div+1)).
//   * Slave mode oversamples SCK/CS/MOSI through 2-FF synchronisers, so the
//     external SCK must be <= pclk/8.
//   * Frame size 8/16/32 bit, MSB- or LSB-first, all four CPOL/CPHA modes.
// -----------------------------------------------------------------------------
module apb_spi_core (
  input  wire        clk,
  input  wire        rst_n,
  // configuration
  input  wire        en,
  input  wire        mstr,
  input  wire        cpol,
  input  wire        cpha,
  input  wire        lsbf,
  input  wire [1:0]  fsize,      // 0:8 1:16 2,3:32
  input  wire        loop,       // master: internal MOSI->MISO
  input  wire        rx_dis,     // do not store received frames
  input  wire [15:0] div,
  input  wire [3:0]  cs_sel,
  input  wire        cs_manual,
  input  wire        cs_assert,
  // TX FIFO (show-ahead)
  input  wire        tx_empty,
  input  wire [31:0] tx_data,
  output reg         tx_pop,
  // RX FIFO
  input  wire        rx_full,
  output reg         rx_push,
  output reg  [31:0] rx_wdata,
  // status / events
  output wire        busy,
  output reg         rx_ovf_set,
  output reg         tx_unf_set,
  output reg         done_set,
  // pins
  output wire        sck_o,
  output wire        sck_oe,
  input  wire        sck_i,
  output wire        mosi_o,
  output wire        mosi_oe,
  input  wire        mosi_i,
  input  wire        miso_i,
  output wire        miso_o,
  output wire        miso_oe,
  output wire [3:0]  cs_n_o,
  output wire        cs_n_oe,
  input  wire        cs_n_i
);
  // ---------------------------------------------------------------- helpers
  wire [5:0] nbits = (fsize == 2'd0) ? 6'd8 : (fsize == 2'd1) ? 6'd16 : 6'd32;
  wire [31:0] fmask = (fsize == 2'd0) ? 32'h0000_00FF :
                      (fsize == 2'd1) ? 32'h0000_FFFF : 32'hFFFF_FFFF;

  function [31:0] rx_shift;            // shift one received bit into sr
    input [31:0] sr;
    input        b;
    input        lsb_first;
    input [5:0]  n;
    begin
      if (lsb_first) begin
        rx_shift = sr >> 1;
        rx_shift[n-1] = b;
      end else begin
        rx_shift = {sr[30:0], b};
      end
    end
  endfunction

  function cur_bit;                    // bit to transmit from sr
    input [31:0] sr;
    input        lsb_first;
    input [5:0]  n;
    begin
      cur_bit = lsb_first ? sr[0] : sr[n-1];
    end
  endfunction

  function [31:0] tx_shift;
    input [31:0] sr;
    input        lsb_first;
    begin
      tx_shift = lsb_first ? (sr >> 1) : (sr << 1);
    end
  endfunction

  wire m_mode = en &  mstr;
  wire s_mode = en & ~mstr;

  // ================================================================ master
  localparam M_IDLE = 3'd0, M_SETUP = 3'd1, M_XFER = 3'd2, M_NEXT = 3'd3, M_END = 3'd4;
  reg [2:0]  mst;
  reg [15:0] cnt;
  reg        sck_int;          // normalised clock: 0 = idle level
  reg [5:0]  bitcnt;
  reg [31:0] m_tx_sr, m_rx_sr;
  reg        m_mosi;
  reg        cs_act;

  wire tick   = (cnt == div);
  wire m_rxin = loop ? m_mosi : miso_i;

  // ================================================================ slave
  reg [2:0]  sck_s, cs_s;
  reg [1:0]  mosi_s;
  reg [5:0]  s_bitcnt;
  reg [31:0] s_tx_sr, s_rx_sr;
  reg        s_miso;
  reg        s_ld, s_pend, s_empt;

  wire sck_n    = sck_s[1] ^ cpol;          // normalised synchronised SCK
  wire sck_n_d  = sck_s[2] ^ cpol;
  wire s_lead   = ~sck_n_d &  sck_n;
  wire s_trail  =  sck_n_d & ~sck_n;
  wire cs_now   = ~cs_s[1];
  wire cs_prev  = ~cs_s[2];
  wire s_cs_on  = s_mode & cs_now & ~cs_prev;
  wire s_cs_off = s_mode & ~cs_now & cs_prev;
  wire s_act    = s_mode & cs_now;
  wire s_din    = mosi_s[1];

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sck_s  <= 3'b000;
      cs_s   <= 3'b111;
      mosi_s <= 2'b00;
    end else begin
      sck_s  <= {sck_s[1:0], sck_i};
      cs_s   <= {cs_s[1:0], cs_n_i};
      mosi_s <= {mosi_s[0], mosi_i};
    end
  end

  // ================================================================ main
  reg [31:0] rx_next;   // scratch

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mst        <= M_IDLE;
      cnt        <= 16'd0;
      sck_int    <= 1'b0;
      bitcnt     <= 6'd0;
      m_tx_sr    <= 32'd0;
      m_rx_sr    <= 32'd0;
      m_mosi     <= 1'b0;
      cs_act     <= 1'b0;
      s_bitcnt   <= 6'd0;
      s_tx_sr    <= 32'd0;
      s_rx_sr    <= 32'd0;
      s_miso     <= 1'b0;
      s_ld       <= 1'b0;
      s_pend     <= 1'b0;
      s_empt     <= 1'b0;
      tx_pop     <= 1'b0;
      rx_push    <= 1'b0;
      rx_wdata   <= 32'd0;
      rx_ovf_set <= 1'b0;
      tx_unf_set <= 1'b0;
      done_set   <= 1'b0;
    end else begin
      tx_pop     <= 1'b0;
      rx_push    <= 1'b0;
      rx_ovf_set <= 1'b0;
      tx_unf_set <= 1'b0;
      done_set   <= 1'b0;

      // ------------------------------------------------------ master FSM
      if (!m_mode) begin
        mst     <= M_IDLE;
        cnt     <= 16'd0;
        sck_int <= 1'b0;
        cs_act  <= 1'b0;
      end else begin
        if (mst != M_IDLE) cnt <= tick ? 16'd0 : cnt + 16'd1;
        case (mst)
          M_IDLE: begin
            cnt     <= 16'd0;
            sck_int <= 1'b0;
            if (!tx_empty && !tx_pop) begin
              cs_act  <= 1'b1;
              tx_pop  <= 1'b1;
              bitcnt  <= 6'd0;
              m_rx_sr <= 32'd0;
              if (!cpha) begin
                m_mosi  <= cur_bit(tx_data, lsbf, nbits);
                m_tx_sr <= tx_shift(tx_data, lsbf);
              end else begin
                m_tx_sr <= tx_data;
              end
              mst <= M_SETUP;
            end
          end
          M_SETUP: if (tick) mst <= M_XFER;
          M_XFER: if (tick) begin
            sck_int <= ~sck_int;
            if (!sck_int) begin                        // leading edge
              if (!cpha) m_rx_sr <= rx_shift(m_rx_sr, m_rxin, lsbf, nbits);
              else begin
                m_mosi  <= cur_bit(m_tx_sr, lsbf, nbits);
                m_tx_sr <= tx_shift(m_tx_sr, lsbf);
              end
            end else begin                             // trailing edge
              rx_next = cpha ? rx_shift(m_rx_sr, m_rxin, lsbf, nbits) : m_rx_sr;
              m_rx_sr <= rx_next;
              if (bitcnt == nbits - 6'd1) begin
                bitcnt <= 6'd0;
                mst    <= M_NEXT;
                if (!rx_dis) begin
                  if (rx_full) rx_ovf_set <= 1'b1;
                  else begin
                    rx_push  <= 1'b1;
                    rx_wdata <= rx_next & fmask;
                  end
                end
              end else begin
                bitcnt <= bitcnt + 6'd1;
                if (!cpha) begin
                  m_mosi  <= cur_bit(m_tx_sr, lsbf, nbits);
                  m_tx_sr <= tx_shift(m_tx_sr, lsbf);
                end
              end
            end
          end
          M_NEXT: if (tick) begin
            if (!tx_empty) begin                       // back-to-back frame
              tx_pop  <= 1'b1;
              m_rx_sr <= 32'd0;
              if (!cpha) begin
                m_mosi  <= cur_bit(tx_data, lsbf, nbits);
                m_tx_sr <= tx_shift(tx_data, lsbf);
              end else begin
                m_tx_sr <= tx_data;
              end
              mst <= M_XFER;
            end else begin
              cs_act <= 1'b0;
              mst    <= M_END;
            end
          end
          M_END: if (tick) begin
            done_set <= 1'b1;
            mst      <= M_IDLE;
          end
          default: mst <= M_IDLE;
        endcase
      end

      // ------------------------------------------------------ slave engine
      // A frame's first bit is presented by *peeking* the TX FIFO; the word
      // is only popped at the first sample edge, so a prefetch at the end of
      // the final CPHA=0 frame never consumes a word.
      if (s_cs_on) begin
        s_bitcnt <= 6'd0;
        s_rx_sr  <= 32'd0;
        s_pend   <= 1'b0;
        if (!cpha) begin
          s_miso  <= tx_empty ? 1'b0 : cur_bit(tx_data, lsbf, nbits);
          s_tx_sr <= tx_empty ? 32'd0 : tx_shift(tx_data, lsbf);
          s_pend  <= 1'b1;
          s_empt  <= tx_empty;
          s_ld    <= 1'b0;
        end else begin
          s_ld    <= 1'b1;
        end
      end else if (s_act && (s_lead || s_trail)) begin
        if (s_lead ^ cpha) begin                       // sample edge
          rx_next = rx_shift(s_rx_sr, s_din, lsbf, nbits);
          if (s_pend) begin
            s_pend <= 1'b0;
            if (s_empt) tx_unf_set <= 1'b1;
            else        tx_pop     <= 1'b1;
          end
          if (s_bitcnt == nbits - 6'd1) begin
            s_bitcnt <= 6'd0;
            s_rx_sr  <= 32'd0;
            s_ld     <= 1'b1;
            if (!rx_dis) begin
              if (rx_full) rx_ovf_set <= 1'b1;
              else begin
                rx_push  <= 1'b1;
                rx_wdata <= rx_next & fmask;
              end
            end
          end else begin
            s_bitcnt <= s_bitcnt + 6'd1;
            s_rx_sr  <= rx_next;
          end
        end else begin                                 // drive edge
          if (s_ld) begin
            s_ld    <= 1'b0;
            s_pend  <= 1'b1;
            s_empt  <= tx_empty;
            s_miso  <= tx_empty ? 1'b0 : cur_bit(tx_data, lsbf, nbits);
            s_tx_sr <= tx_empty ? 32'd0 : tx_shift(tx_data, lsbf);
          end else begin
            s_miso  <= cur_bit(s_tx_sr, lsbf, nbits);
            s_tx_sr <= tx_shift(s_tx_sr, lsbf);
          end
        end
      end else if (s_cs_off) begin
        done_set <= 1'b1;
        s_pend   <= 1'b0;
        s_ld     <= 1'b0;
      end
    end
  end


  // ================================================================ pins
  assign busy    = (m_mode && mst != M_IDLE) || s_act;
  assign sck_o   = sck_int ^ cpol;
  assign sck_oe  = m_mode;
  assign mosi_o  = m_mosi;
  assign mosi_oe = m_mode;
  assign miso_o  = s_miso;
  assign miso_oe = s_act;
  assign cs_n_o  = ~(cs_sel & {4{cs_manual ? cs_assert : cs_act}});
  assign cs_n_oe = m_mode;
endmodule
