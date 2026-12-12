// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// apb_i2c_core : I2C master + 7-bit slave engine (Magpie_M1A, clean-room)
//
//   * Single clock (pclk).  SCL/SDA are open-drain: *_oe = 1 pulls the line low.
//   * Master base tick = (div+1) pclk cycles. The nominal data-bit period
//     is 4*(div+1)+scl_low_extra+scl_high_extra cycles; the input filter
//     and clock stretching increase the actual period.
//   * Master command word (13 bit):
//       [7:0] data  [8] START  [9] STOP  [10] READ  [11] NACK  [12] NOBYTE
//     START -> (repeated) start before the byte, STOP -> stop after it,
//     READ  -> receive a byte (ack with !NACK), else transmit data,
//     NOBYTE-> no byte phase (pure START and/or STOP).
//   * Master halts (holds the bus) while halt=1 (NACK / ARBLOST flags pending).
//   * Slave: 7-bit address, always ACKs when addressed, stretches SCL while
//     its TX FIFO is empty (read) or RX FIFO is full (write).
// -----------------------------------------------------------------------------
module apb_i2c_core #(
  parameter FILT = 4             // input glitch filter length (pclk cycles)
) (
  input  wire        clk,
  input  wire        rst_n,
  // configuration
  input  wire        en,
  input  wire        slv_en,
  input  wire [15:0] div,
  input  wire [15:0] scl_low_extra, scl_high_extra,
  input  wire [6:0]  own_addr,
  input  wire        halt,
  // master command FIFO
  input  wire        cmd_empty,
  input  wire [12:0] cmd_data,
  output reg         cmd_pop,
  // master RX FIFO
  output reg         rx_push,
  output reg  [7:0]  rx_wdata,
  input  wire        rx_full,
  // slave TX FIFO
  input  wire        stx_empty,
  input  wire [7:0]  stx_data,
  output reg         stx_pop,
  // slave RX FIFO
  input  wire        srx_full,
  output reg         srx_push,
  output reg  [7:0]  srx_wdata,
  // status / events
  output wire        m_busy,
  output reg         bus_busy,
  output wire        s_addressed,
  output wire        s_dir,          // 1 = master reads from us
  output wire        s_txreq,
  output reg         nack_set,
  output reg         arb_set,
  output reg         done_set,
  output reg         saddr_set,
  output reg         sstop_set,
  // pins (open drain)
  output wire        scl_o,
  output wire        scl_oe,
  input  wire        scl_i,
  output wire        sda_o,
  output wire        sda_oe,
  input  wire        sda_i
);
  // ============================================================ input filter
  reg [1:0] scl_sy, sda_sy;
  reg       scl_f, sda_f, scl_d, sda_d;
  reg [3:0] scl_cnt, sda_cnt;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      scl_sy <= 2'b11; sda_sy <= 2'b11;
      scl_f  <= 1'b1;  sda_f  <= 1'b1;
      scl_d  <= 1'b1;  sda_d  <= 1'b1;
      scl_cnt <= 4'd0; sda_cnt <= 4'd0;
    end else begin
      scl_sy <= {scl_sy[0], scl_i};
      sda_sy <= {sda_sy[0], sda_i};
      scl_d  <= scl_f;
      sda_d  <= sda_f;
      if (scl_sy[1] == scl_f) scl_cnt <= 4'd0;
      else if (scl_cnt == FILT[3:0]) begin scl_f <= scl_sy[1]; scl_cnt <= 4'd0; end
      else scl_cnt <= scl_cnt + 4'd1;
      if (sda_sy[1] == sda_f) sda_cnt <= 4'd0;
      else if (sda_cnt == FILT[3:0]) begin sda_f <= sda_sy[1]; sda_cnt <= 4'd0; end
      else sda_cnt <= sda_cnt + 4'd1;
    end
  end

  wire scl_rise = scl_f & ~scl_d;
  wire scl_fall = ~scl_f & scl_d;
  wire start_det = scl_f & scl_d & sda_d & ~sda_f;
  wire stop_det  = scl_f & scl_d & ~sda_d & sda_f;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n)          bus_busy <= 1'b0;
    else if (!en)        bus_busy <= 1'b0;
    else if (start_det)  bus_busy <= 1'b1;
    else if (stop_det)   bus_busy <= 1'b0;
  end

  // ============================================================ master
  localparam M_IDLE  = 4'd0,
             M_S0    = 4'd1,  // release SDA (SCL may be low: repeated start)
             M_S1    = 4'd2,  // release SCL, wait high + 1 tick
             M_S2    = 4'd3,  // SDA low, 2 ticks
             M_S3    = 4'd4,  // SCL low, 1 tick
             M_B0    = 4'd5,  // SCL low: set SDA, 1 tick
             M_B1    = 4'd6,  // release SCL, wait high + 1 tick
             M_B2    = 4'd7,  // sample, 1 tick
             M_B3    = 4'd8,  // SCL low, 1 tick
             M_BEND  = 4'd9,  // byte done
             M_P0    = 4'd10, // SDA low, 1 tick
             M_P1    = 4'd11, // release SCL, wait high + 1 tick
             M_P2    = 4'd12, // release SDA, 2 ticks (bus free)
             M_WAITB = 4'd13; // wait for foreign STOP before START

  reg [3:0]  mst;
  reg [17:0] cnt;
  reg [1:0]  tq;             // tick count within a phase
  reg        m_scl_low, m_sda_low;
  reg        own;            // we issued START, no STOP yet
  reg [12:0] cmd;
  reg [3:0]  bitn;           // 0..7 data, 8 = ack
  reg [7:0]  sh;
  reg        ack_bit;

  // A nonzero SCLT also lengthens START/STOP setup. This lets Standard
  // mode meet its longer setup requirement while SCLT=0 stays cycle exact.
  wire sclt_enabled = |scl_low_extra | |scl_high_extra;
  wire [17:0] tick_limit = ((mst == M_S1 || mst == M_P1) && sclt_enabled) ?
      ({2'b0, div} + {2'b0, div} + 18'd1 + {2'b0, scl_low_extra}) :
      ({2'b0, div} + (((mst == M_B0) || (mst == M_P2 && tq == 2'd1)) ?
       {2'b0, scl_low_extra} : (mst == M_B2) ? {2'b0, scl_high_extra} : 18'd0));
  wire tick = (cnt == tick_limit);
  wire c_stop   = cmd[9];
  wire c_read   = cmd[10];
  wire c_nack   = cmd[11];
  wire c_nobyte = cmd[12];

  // transmitted SDA value for current bit (1 = released)
  wire tx_bit = (bitn == 4'd8) ? (c_read ? c_nack : 1'b1)
                               : (c_read ? 1'b1   : sh[7]);

  assign m_busy = (mst != M_IDLE);

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mst <= M_IDLE; cnt <= 18'd0; tq <= 2'd0;
      m_scl_low <= 1'b0; m_sda_low <= 1'b0; own <= 1'b0;
      cmd <= 13'd0; bitn <= 4'd0; sh <= 8'd0; ack_bit <= 1'b0;
      cmd_pop <= 1'b0; rx_push <= 1'b0; rx_wdata <= 8'd0;
      nack_set <= 1'b0; arb_set <= 1'b0; done_set <= 1'b0;
    end else begin
      cmd_pop  <= 1'b0;
      rx_push  <= 1'b0;
      nack_set <= 1'b0;
      arb_set  <= 1'b0;
      done_set <= 1'b0;
      cnt <= (mst == M_IDLE || tick) ? 18'd0 : cnt + 18'd1;

      if (!en) begin
        mst <= M_IDLE; m_scl_low <= 1'b0; m_sda_low <= 1'b0; own <= 1'b0; tq <= 2'd0;
      end else begin
        case (mst)
          M_IDLE: begin
            tq <= 2'd0;
            if (!cmd_empty && !cmd_pop && !halt && !nack_set && !arb_set) begin
              cmd     <= cmd_data;
              sh      <= cmd_data[7:0];
              cmd_pop <= 1'b1;
              if (cmd_data[8])
                mst <= (bus_busy && !own) ? M_WAITB : M_S0;
              else if (!cmd_data[12])
                mst <= M_B0;
              else if (cmd_data[9])
                mst <= M_P0;
              else
                mst <= M_IDLE;
              bitn <= 4'd0;
            end
          end
          M_WAITB: if (!bus_busy) mst <= M_S0;
          // ---------------- START / repeated START
          M_S0: begin
            m_sda_low <= 1'b0;
            if (tick) mst <= M_S1;
          end
          M_S1: begin
            m_scl_low <= 1'b0;
            if (!scl_f) cnt <= 18'd0;                // clock stretching
            else if (tick) begin
              if (!sda_f) begin                      // someone holds SDA
                arb_set <= 1'b1; own <= 1'b0; mst <= M_IDLE;
              end else mst <= M_S2;
            end
          end
          M_S2: begin
            m_sda_low <= 1'b1;
            own       <= 1'b1;
            if (tick) begin
              tq <= tq + 2'd1;
              if (tq == 2'd1) begin tq <= 2'd0; mst <= M_S3; end
            end
          end
          M_S3: begin
            m_scl_low <= 1'b1;
            if (tick) begin
              bitn <= 4'd0;
              mst  <= c_nobyte ? (c_stop ? M_P0 : M_IDLE) : M_B0;
            end
          end
          // ---------------- byte (8 data + ack)
          M_B0: begin
            m_scl_low <= 1'b1;
            m_sda_low <= ~tx_bit;
            if (tick) mst <= M_B1;
          end
          M_B1: begin
            m_scl_low <= 1'b0;
            if (!scl_f) cnt <= 18'd0;
            else if (tick) mst <= M_B2;
          end
          M_B2: if (tick) begin
            if (bitn == 4'd8) begin
              ack_bit <= sda_f;
            end else begin
              if (!c_read && tx_bit && !sda_f) begin  // lost arbitration
                arb_set   <= 1'b1;
                own       <= 1'b0;
                m_scl_low <= 1'b0;
                m_sda_low <= 1'b0;
                mst       <= M_IDLE;
              end
              sh <= {sh[6:0], sda_f};
            end
            if (!(!c_read && bitn != 4'd8 && tx_bit && !sda_f)) mst <= M_B3;
          end
          M_B3: begin
            m_scl_low <= 1'b1;
            if (tick) begin
              if (bitn == 4'd8) mst <= M_BEND;
              else begin bitn <= bitn + 4'd1; mst <= M_B0; end
            end
          end
          M_BEND: begin
            m_sda_low <= 1'b0;                        // SCL is low: release SDA
            if (c_read) begin
              rx_push  <= ~rx_full;
              rx_wdata <= sh;
            end
            if (!c_read && ack_bit) begin             // NACK received: halt
              nack_set <= 1'b1;
              mst      <= M_IDLE;
            end else if (c_stop) mst <= M_P0;
            else begin
              mst <= M_IDLE;
              if (cmd_empty) done_set <= 1'b1;
            end
          end
          // ---------------- STOP
          M_P0: begin
            m_scl_low <= 1'b1;
            m_sda_low <= 1'b1;
            if (tick) mst <= M_P1;
          end
          M_P1: begin
            m_scl_low <= 1'b0;
            if (!scl_f) cnt <= 18'd0;
            else if (tick) mst <= M_P2;
          end
          M_P2: begin
            m_sda_low <= 1'b0;
            own       <= 1'b0;
            if (tick) begin
              tq <= tq + 2'd1;
              if (tq == 2'd1) begin tq <= 2'd0; mst <= M_IDLE; done_set <= 1'b1; end
            end
          end
          default: mst <= M_IDLE;
        endcase
      end
    end
  end

  // ============================================================ slave
  localparam S_IDLE = 3'd0, S_ADDR = 3'd1, S_AACK = 3'd2, S_TXLD = 3'd3,
             S_TX   = 3'd4, S_TACK = 3'd5, S_RX   = 3'd6, S_RXPU = 3'd7;
  reg [2:0] sst;
  reg [3:0] sbit;
  reg [7:0] ssh;
  reg       s_sda_low, s_scl_low;
  reg       s_addr_r, s_dir_r, s_ackok, s_rxack;
  reg       s_su;            // data set up while SCL still stretched
  reg [15:0] s_cnt;

  assign s_addressed = s_addr_r;
  assign s_dir       = s_dir_r;
  assign s_txreq     = (sst == S_TXLD) & stx_empty & ~s_su;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sst <= S_IDLE; sbit <= 4'd0; ssh <= 8'd0;
      s_sda_low <= 1'b0; s_scl_low <= 1'b0;
      s_addr_r <= 1'b0; s_dir_r <= 1'b0; s_ackok <= 1'b0; s_rxack <= 1'b0;
      s_su <= 1'b0; s_cnt <= 16'd0;
      stx_pop <= 1'b0; srx_push <= 1'b0; srx_wdata <= 8'd0;
      saddr_set <= 1'b0; sstop_set <= 1'b0;
    end else begin
      stx_pop   <= 1'b0;
      srx_push  <= 1'b0;
      saddr_set <= 1'b0;
      sstop_set <= 1'b0;
      if (!(en && slv_en)) begin
        sst <= S_IDLE; s_sda_low <= 1'b0; s_scl_low <= 1'b0; s_addr_r <= 1'b0; s_su <= 1'b0;
      end else if (stop_det) begin
        if (s_addr_r) sstop_set <= 1'b1;
        sst <= S_IDLE; s_sda_low <= 1'b0; s_scl_low <= 1'b0; s_addr_r <= 1'b0; s_su <= 1'b0;
      end else if (start_det) begin
        sst <= S_ADDR; sbit <= 4'd0; s_sda_low <= 1'b0; s_scl_low <= 1'b0; s_addr_r <= 1'b0; s_su <= 1'b0;
      end else begin
        case (sst)
          S_IDLE: ;
          S_ADDR: begin
            if (scl_rise) begin ssh <= {ssh[6:0], sda_f}; sbit <= sbit + 4'd1; end
            if (scl_fall && sbit == 4'd8) begin
              if (ssh[7:1] == own_addr) begin
                s_sda_low <= 1'b1;                     // ACK
                s_addr_r  <= 1'b1;
                s_dir_r   <= ssh[0];
                saddr_set <= 1'b1;
                sst       <= S_AACK;
              end else sst <= S_IDLE;                  // not us: ignore until START/STOP
            end
          end
          S_AACK: if (scl_fall) begin
            sbit <= 4'd0;
            if (s_dir_r) sst <= S_TXLD;
            else begin s_sda_low <= 1'b0; sst <= S_RX; end
          end
          S_TXLD: begin                                // SCL is low here
            if (s_su) begin                            // t_SU;DAT before releasing SCL
              if (s_cnt == div) begin
                s_su <= 1'b0; s_scl_low <= 1'b0; sst <= S_TX;
              end else s_cnt <= s_cnt + 16'd1;
            end else if (stx_empty) s_scl_low <= 1'b1; // stretch
            else begin
              stx_pop   <= 1'b1;
              ssh       <= {stx_data[6:0], 1'b0};
              s_sda_low <= ~stx_data[7];
              sbit      <= 4'd1;
              if (s_scl_low) begin                     // we stretched: keep SCL low
                s_su  <= 1'b1;                         // for one quarter period
                s_cnt <= 16'd0;
              end else sst <= S_TX;
            end
          end
          S_TX: if (scl_fall) begin
            if (sbit == 4'd8) begin
              s_sda_low <= 1'b0;
              sst       <= S_TACK;
            end else begin
              s_sda_low <= ~ssh[7];
              ssh       <= {ssh[6:0], 1'b0};
              sbit      <= sbit + 4'd1;
            end
          end
          S_TACK: begin
            if (scl_rise) s_ackok <= ~sda_f;
            if (scl_fall) sst <= s_ackok ? S_TXLD : S_IDLE;
          end
          S_RX: begin
            if (scl_rise && !s_rxack) begin ssh <= {ssh[6:0], sda_f}; sbit <= sbit + 4'd1; end
            if (s_rxack && scl_fall) begin s_sda_low <= 1'b0; s_rxack <= 1'b0; end
            if (scl_fall && sbit == 4'd8) sst <= S_RXPU;
          end
          S_RXPU: begin                                // SCL is low here
            if (s_su) begin                            // ACK set up before releasing SCL
              if (s_cnt == div) begin
                s_su <= 1'b0; s_scl_low <= 1'b0; sst <= S_RX;
              end else s_cnt <= s_cnt + 16'd1;
            end else if (srx_full) s_scl_low <= 1'b1;
            else begin
              srx_push  <= 1'b1;
              srx_wdata <= ssh;
              s_sda_low <= 1'b1;                       // ACK
              s_rxack   <= 1'b1;
              sbit      <= 4'd0;
              if (s_scl_low) begin
                s_su  <= 1'b1;
                s_cnt <= 16'd0;
              end else sst <= S_RX;
            end
          end
          default: sst <= S_IDLE;
        endcase
      end
    end
  end

  // ============================================================ pins
  assign scl_o  = 1'b0;
  assign sda_o  = 1'b0;
  assign scl_oe = m_scl_low | s_scl_low;
  assign sda_oe = m_sda_low | s_sda_low;
endmodule
