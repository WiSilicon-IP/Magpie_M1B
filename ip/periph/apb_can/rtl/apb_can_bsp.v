// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// apb_can_bsp : CAN 2.0A/B bit-stream processor (Magpie_M1A, clean-room)
//
//   One frame parser follows the bus at every sample point (the transmitter
//   reads back its own frame).  The bit to drive at each transmit point is
//   derived from the parser position, so stuffing, CRC and arbitration all
//   come from the same state.
//
//   Implemented: std/ext data+remote frames, bit (de)stuffing, CRC-15,
//   arbitration, ACK, bit/stuff/CRC/form/ACK errors, active/passive error
//   flags + delimiter, TEC/REC, error-passive suspend, bus-off with
//   128x11 recessive-bit recovery, bus integration (11 recessive).
//   Not implemented: overload frame generation (a dominant bit during
//   intermission is treated as SOF).
// -----------------------------------------------------------------------------
module apb_can_bsp (
  input  wire        clk,
  input  wire        rst_n,
  input  wire        init,
  input  wire        silent,
  input  wire        stm,          // self-test: missing ACK is not an error
  input  wire        rx_own,       // store own transmitted frames (loopback)
  input  wire        oneshot,
  // bit timing
  input  wire        sample_pt,
  input  wire        b,            // sampled bus value
  input  wire        tx_pt,
  output reg         tx_bit,       // registered bit on the bus (1 = recessive)
  output wire        hs_allowed,
  // transmit buffer
  input  wire        txreq_set,
  input  wire        abort,
  input  wire [28:0] t_id,
  input  wire        t_ide,
  input  wire        t_rtr,
  input  wire [3:0]  t_dlc,
  input  wire [63:0] t_data,       // bus order: byte0 in [63:56]
  // received frame
  output reg         rx_valid,     // one-cycle strobe, frame in r_*
  output reg  [28:0] r_id,
  output reg         r_ide,
  output reg         r_rtr,
  output reg  [3:0]  r_dlc,
  output reg  [63:0] r_data,       // right aligned, last byte in [7:0]
  // status
  output reg         tx_pending,
  output wire        tx_active,
  output wire        rx_active,
  output wire        bus_idle,
  output wire        epass,
  output wire        boff,
  output reg  [8:0]  tec,
  output reg  [7:0]  rec,
  output reg  [2:0]  lec,
  output reg         ev_txok,
  output reg         ev_txfail,
  output reg         ev_arblost,
  output reg         ev_err,
  output reg         ev_boff
);
  // ---------------------------------------------------------------- fields
  localparam F_INTEG = 5'd0,  F_IDLE = 5'd1,  F_ID_A  = 5'd2,  F_RTRA = 5'd3,
             F_IDE   = 5'd4,  F_ID_B = 5'd5,  F_RTR   = 5'd6,  F_R1   = 5'd7,
             F_R0    = 5'd8,  F_DLC  = 5'd9,  F_DATA  = 5'd10, F_CRC  = 5'd11,
             F_CRCD  = 5'd12, F_ACK  = 5'd13, F_ACKD  = 5'd14, F_EOF  = 5'd15,
             F_INTER = 5'd16, F_SUSP = 5'd17, F_ERRF  = 5'd18, F_ERRD = 5'd19,
             F_ERRD2 = 5'd20, F_BOFF = 5'd21;

  localparam LEC_NONE = 3'd0, LEC_STUFF = 3'd1, LEC_FORM = 3'd2, LEC_ACK = 3'd3,
             LEC_BIT1 = 3'd4, LEC_BIT0  = 3'd5, LEC_CRC  = 3'd6;

  reg [4:0]  fld;
  reg [6:0]  bcnt;
  reg [2:0]  scnt;            // consecutive equal bits (stuff counter)
  reg        slast;
  reg [14:0] crc, crc_rx;
  reg        crc_err;
  reg        txing;           // we own the frame on the bus
  reg        was_tx;          // last frame was ours (for suspend)
  reg        rtra;
  reg [6:0]  nbits;           // data bits of current frame
  reg        abort_req;
  reg [3:0]  b11;             // recessive bit counter (integration / bus-off)
  reg [6:0]  b128;            // bus-off recovery occurrences

  assign epass     = (tec >= 9'd128) || (rec >= 8'd128);
  assign boff      = (fld == F_BOFF);
  assign tx_active = txing;
  assign rx_active = !txing && (fld >= F_ID_A) && (fld <= F_EOF);
  assign bus_idle  = (fld == F_IDLE);
  assign hs_allowed = (fld == F_IDLE) || (fld == F_SUSP) || (fld == F_INTER) || (fld == F_INTEG);

  wire in_stuff  = ((fld >= F_ID_A) && (fld <= F_CRC)) || ((fld == F_CRCD) && (scnt == 3'd5));
  wire stuff_now = in_stuff && (scnt == 3'd5);
  wire arb_fld   = (fld == F_ID_A) || (fld == F_RTRA) || (fld == F_IDE) ||
                   (fld == F_ID_B) || (fld == F_RTR);
  wire can_start = tx_pending && !silent && !init;

  function [14:0] crc_step;
    input [14:0] c;
    input        d;
    begin
      crc_step = {c[13:0], 1'b0} ^ ((d ^ c[14]) ? 15'h4599 : 15'h0000);
    end
  endfunction

  // ---------------------------------------------------------------- next tx bit
  reg nxt;
  always @(*) begin
    nxt = 1'b1;
    if (init || silent) nxt = 1'b1;
    else if (fld == F_ERRF) nxt = epass ? 1'b1 : 1'b0;
    else if (fld == F_IDLE) nxt = can_start ? 1'b0 : 1'b1;          // SOF
    else if (fld == F_ACK)  nxt = (!txing && !crc_err) ? 1'b0 : 1'b1;
    else if (txing) begin
      if (stuff_now) nxt = ~slast;
      else case (fld)
        F_ID_A: nxt = t_id[5'd28 - bcnt[4:0]];
        F_RTRA: nxt = t_ide ? 1'b1 : t_rtr;
        F_IDE:  nxt = t_ide;
        F_ID_B: nxt = t_id[5'd17 - bcnt[4:0]];
        F_RTR:  nxt = t_rtr;
        F_R1:   nxt = 1'b0;
        F_R0:   nxt = 1'b0;
        F_DLC:  nxt = t_dlc[2'd3 - bcnt[1:0]];
        F_DATA: nxt = t_data[6'd63 - bcnt[5:0]];
        F_CRC:  nxt = crc[4'd14 - bcnt[3:0]];
        default: nxt = 1'b1;
      endcase
    end
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n)       tx_bit <= 1'b1;
    else if (init)    tx_bit <= 1'b1;
    else if (tx_pt)   tx_bit <= nxt;
  end


  // ---------------------------------------------------------------- error task
  // (implemented inline below as a macro-like block)
  reg        err;
  reg [2:0]  err_code;
  reg        ok_rx, ok_tx, lost;
  reg [9:0]  tec_n;
  reg [3:0]  rdlc;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      fld <= F_INTEG; bcnt <= 7'd0; scnt <= 3'd0; slast <= 1'b1;
      crc <= 15'd0; crc_rx <= 15'd0; crc_err <= 1'b0;
      txing <= 1'b0; was_tx <= 1'b0; rtra <= 1'b0; nbits <= 7'd0;
      abort_req <= 1'b0; b11 <= 4'd0; b128 <= 7'd0;
      tx_pending <= 1'b0; tec <= 9'd0; rec <= 8'd0; lec <= LEC_NONE;
      r_id <= 29'd0; r_ide <= 1'b0; r_rtr <= 1'b0; r_dlc <= 4'd0; r_data <= 64'd0;
      rx_valid <= 1'b0;
      ev_txok <= 1'b0; ev_txfail <= 1'b0; ev_arblost <= 1'b0; ev_err <= 1'b0; ev_boff <= 1'b0;
    end else begin
      rx_valid   <= 1'b0;
      ev_txok    <= 1'b0;
      ev_txfail  <= 1'b0;
      ev_arblost <= 1'b0;
      ev_err     <= 1'b0;
      ev_boff    <= 1'b0;

      // ------------------------------------------------ transmit requests
      if (txreq_set && !init && fld != F_BOFF) begin
        tx_pending <= 1'b1;
        abort_req  <= 1'b0;
      end
      if (abort && tx_pending) begin
        if (!txing) begin tx_pending <= 1'b0; ev_txfail <= 1'b1; end
        else abort_req <= 1'b1;
      end

      if (init) begin
        fld <= F_INTEG; b11 <= 4'd0; txing <= 1'b0; tx_pending <= 1'b0;
        abort_req <= 1'b0;
        if (fld == F_BOFF) begin tec <= 9'd0; rec <= 8'd0; end
      end else if (sample_pt) begin
        err = 1'b0; err_code = LEC_NONE; ok_rx = 1'b0; ok_tx = 1'b0; lost = 1'b0;

        // ---------------------------------------------- stuffed region
        if (in_stuff && stuff_now) begin
          // stuff bit
          if (b == slast) begin err = 1'b1; err_code = LEC_STUFF; end
          else if (txing && b != tx_bit) begin
            err = 1'b1; err_code = tx_bit ? LEC_BIT1 : LEC_BIT0;
          end
          scnt  <= 3'd1;
          slast <= b;
        end else begin
          if (in_stuff) begin
            scnt  <= (b == slast) ? scnt + 3'd1 : 3'd1;
            slast <= b;
          end
          // ------------------------------------------ transmitter monitor
          if (txing && b != tx_bit && fld != F_ACK && fld != F_ERRF && fld != F_ERRD &&
              fld != F_ERRD2 && fld != F_INTER && fld != F_SUSP && fld != F_IDLE) begin
            if (arb_fld && tx_bit && !b) begin
              lost = 1'b1;
            end else begin
              err = 1'b1; err_code = tx_bit ? LEC_BIT1 : LEC_BIT0;
            end
          end
          if (fld >= F_ID_A && fld <= F_DATA) crc <= crc_step(crc, b);

          case (fld)
            F_INTEG, F_BOFF: begin
              if (!b) b11 <= 4'd0;
              else if (b11 == 4'd10) begin
                b11 <= 4'd0;
                if (fld == F_INTEG) fld <= F_IDLE;
                else if (b128 == 7'd127) begin
                  b128 <= 7'd0; tec <= 9'd0; rec <= 8'd0; fld <= F_IDLE;
                end else b128 <= b128 + 7'd1;
              end else b11 <= b11 + 4'd1;
            end
            F_IDLE, F_SUSP, F_INTER: begin
              if (!b) begin                            // SOF
                fld   <= F_ID_A;
                bcnt  <= 7'd0;
                scnt  <= 3'd1;
                slast <= 1'b0;
                crc   <= crc_step(15'd0, 1'b0);
                crc_err <= 1'b0;
                r_id  <= 29'd0;
                r_data <= 64'd0;
                txing <= can_start && (fld != F_SUSP);
              end else if (fld == F_INTER) begin
                if (bcnt == 7'd2) begin
                  bcnt <= 7'd0;
                  fld  <= (was_tx && epass) ? F_SUSP : F_IDLE;
                end else bcnt <= bcnt + 7'd1;
              end else if (fld == F_SUSP) begin
                if (bcnt == 7'd7) begin bcnt <= 7'd0; fld <= F_IDLE; end
                else bcnt <= bcnt + 7'd1;
              end
            end
            F_ID_A: begin
              r_id[28:18] <= {r_id[27:18], b};
              if (bcnt == 7'd10) begin bcnt <= 7'd0; fld <= F_RTRA; end
              else bcnt <= bcnt + 7'd1;
            end
            F_RTRA: begin rtra <= b; fld <= F_IDE; end
            F_IDE: begin
              r_ide <= b;
              bcnt  <= 7'd0;
              if (b) fld <= F_ID_B;
              else begin r_rtr <= rtra; fld <= F_R0; end
            end
            F_ID_B: begin
              r_id[17:0] <= {r_id[16:0], b};
              if (bcnt == 7'd17) begin bcnt <= 7'd0; fld <= F_RTR; end
              else bcnt <= bcnt + 7'd1;
            end
            F_RTR: begin r_rtr <= b; fld <= F_R1; end
            F_R1:  fld <= F_R0;
            F_R0:  begin fld <= F_DLC; bcnt <= 7'd0; end
            F_DLC: begin
              rdlc = {r_dlc[2:0], b};
              r_dlc <= rdlc;
              if (bcnt == 7'd3) begin
                bcnt <= 7'd0;
                if (r_rtr || rdlc == 4'd0) begin nbits <= 7'd0; fld <= F_CRC; end
                else begin
                  nbits <= (rdlc > 4'd8) ? 7'd64 : {rdlc[3:0], 3'b000};
                  fld   <= F_DATA;
                end
              end else bcnt <= bcnt + 7'd1;
            end
            F_DATA: begin
              r_data <= {r_data[62:0], b};
              if (bcnt == nbits - 7'd1) begin bcnt <= 7'd0; fld <= F_CRC; end
              else bcnt <= bcnt + 7'd1;
            end
            F_CRC: begin
              crc_rx <= {crc_rx[13:0], b};
              if (bcnt == 7'd14) begin
                bcnt    <= 7'd0;
                fld     <= F_CRCD;
                crc_err <= ({crc_rx[13:0], b} != crc);
              end else bcnt <= bcnt + 7'd1;
            end
            F_CRCD: begin
              if (!b) begin err = 1'b1; err_code = LEC_FORM; end
              fld <= F_ACK;
            end
            F_ACK: begin
              if (txing && b && !stm) begin err = 1'b1; err_code = LEC_ACK; end
              fld <= F_ACKD;
            end
            F_ACKD: begin
              if (!b) begin err = 1'b1; err_code = LEC_FORM; end
              else if (crc_err && !txing) begin err = 1'b1; err_code = LEC_CRC; end
              fld <= F_EOF; bcnt <= 7'd0;
            end
            F_EOF: begin
              if (!b && (txing || bcnt != 7'd6)) begin err = 1'b1; err_code = LEC_FORM; end
              else begin
                if (!txing && bcnt == 7'd5) ok_rx = 1'b1;
                if (bcnt == 7'd6) begin
                  if (txing) ok_tx = 1'b1;
                  bcnt <= 7'd0;
                  fld  <= F_INTER;
                end else bcnt <= bcnt + 7'd1;
              end
            end
            F_ERRF: begin
              if (bcnt == 7'd5) begin bcnt <= 7'd0; fld <= F_ERRD; end
              else bcnt <= bcnt + 7'd1;
            end
            F_ERRD: if (b) begin bcnt <= 7'd1; fld <= F_ERRD2; end
            F_ERRD2: begin
              if (!b) begin bcnt <= 7'd0; fld <= F_ERRD; end
              else if (bcnt == 7'd7) begin bcnt <= 7'd0; fld <= F_INTER; end
              else bcnt <= bcnt + 7'd1;
            end
            default: fld <= F_INTEG;
          endcase
        end

        // ---------------------------------------------- arbitration lost
        if (lost && !err) begin
          txing <= 1'b0;
          ev_arblost <= 1'b1;
          if (oneshot || abort_req) begin tx_pending <= 1'b0; ev_txfail <= 1'b1; abort_req <= 1'b0; end
        end

        // ---------------------------------------------- frame done
        if (ok_rx) begin
          if (rec > 8'd127) rec <= 8'd120;
          else if (rec != 8'd0) rec <= rec - 8'd1;
          rx_valid <= 1'b1;
          was_tx   <= 1'b0;
        end
        if (ok_tx) begin
          if (tec != 9'd0) tec <= tec - 9'd1;
          tx_pending <= 1'b0;
          abort_req  <= 1'b0;
          ev_txok    <= 1'b1;
          was_tx     <= 1'b1;
          txing      <= 1'b0;
          if (rx_own) rx_valid <= 1'b1;
        end

        // ---------------------------------------------- error
        if (err) begin
          lec    <= err_code;
          ev_err <= 1'b1;
          bcnt   <= 7'd0;
          fld    <= F_ERRF;
          if (txing) begin
            was_tx <= 1'b1;
            txing  <= 1'b0;
            if (!(err_code == LEC_ACK && epass)) begin
              tec_n = {1'b0, tec} + 10'd8;
              if (tec_n > 10'd255) begin
                tec <= 9'd256; fld <= F_BOFF; b11 <= 4'd0; b128 <= 7'd0;
                tx_pending <= 1'b0; ev_boff <= 1'b1; ev_txfail <= 1'b1;
              end else tec <= tec_n[8:0];
            end
            if (oneshot || abort_req) begin
              tx_pending <= 1'b0; ev_txfail <= 1'b1; abort_req <= 1'b0;
            end
          end else begin
            was_tx <= 1'b0;
            if (rec != 8'd255) rec <= rec + 8'd1;
          end
        end
      end
    end
  end
endmodule
