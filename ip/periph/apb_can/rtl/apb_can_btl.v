// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// apb_can_btl : CAN bit timing logic (Magpie_M1A, clean-room)
//
//   tq        = (brp+1) clk cycles
//   bit time  = SYNC(1 tq) + TSEG1(tseg1+1 tq) + TSEG2(tseg2+1 tq)
//   sample point at the end of TSEG1, transmit point at the start of SYNC.
//   Hard synchronisation when hs_allowed (bus idle), otherwise
//   resynchronisation limited to SJW (sjw+1 tq), once per sample point.
// -----------------------------------------------------------------------------
module apb_can_btl (
  input  wire       clk,
  input  wire       rst_n,
  input  wire       run,          // 0 = held in reset (INIT)
  input  wire [9:0] brp,
  input  wire [3:0] tseg1,
  input  wire [2:0] tseg2,
  input  wire [1:0] sjw,
  input  wire       rx,           // synchronised receive bit
  input  wire       hs_allowed,
  input  wire       tx_dom,       // we are currently driving dominant
  output reg        sample_pt,
  output reg        sampled,
  output reg        tx_pt
);
  localparam SEG_SYNC = 2'd0, SEG_TS1 = 2'd1, SEG_TS2 = 2'd2;

  reg [9:0] pres;
  reg [1:0] seg;
  reg [4:0] tqc;
  reg [4:0] ts1_len;
  reg [3:0] ts2_len;
  reg       sync_done;
  reg       rx_d;

  wire       tq_tick = (pres == brp);
  wire       fedge    = rx_d & ~rx;                     // recessive -> dominant
  wire [4:0] sjw_tq  = {3'd0, sjw} + 5'd1;
  wire [4:0] ts1_rld = {1'b0, tseg1} + 5'd1;
  wire [3:0] ts2_rld = {1'b0, tseg2} + 4'd1;
  wire [4:0] late    = tqc + 5'd1;                     // phase error in TS1
  wire [4:0] remain  = {1'b0, ts2_len} - tqc;          // tq left in TS2
  wire       resync_ok = fedge && !sync_done && sampled && !tx_dom;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pres <= 10'd0; seg <= SEG_SYNC; tqc <= 5'd0;
      ts1_len <= 5'd1; ts2_len <= 4'd1; sync_done <= 1'b0; rx_d <= 1'b1;
      sample_pt <= 1'b0; sampled <= 1'b1; tx_pt <= 1'b0;
    end else begin
      rx_d      <= rx;
      sample_pt <= 1'b0;
      tx_pt     <= 1'b0;
      if (!run) begin
        pres <= 10'd0; seg <= SEG_SYNC; tqc <= 5'd0;
        ts1_len <= ts1_rld; ts2_len <= ts2_rld; sync_done <= 1'b0; sampled <= 1'b1;
      end else if (fedge && hs_allowed) begin            // hard sync
        pres      <= 10'd0;
        seg       <= SEG_TS1;
        tqc       <= 5'd0;
        ts1_len   <= ts1_rld;
        ts2_len   <= ts2_rld;
        sync_done <= 1'b1;
        tx_pt     <= 1'b1;
      end else if (resync_ok && seg == SEG_TS1) begin   // late fedge: lengthen TS1
        pres      <= tq_tick ? 10'd0 : pres + 10'd1;
        ts1_len   <= ts1_len + ((late < sjw_tq) ? late : sjw_tq);
        sync_done <= 1'b1;
        if (tq_tick) tqc <= tqc + 5'd1;
      end else if (resync_ok && seg == SEG_TS2) begin   // early fedge: shorten TS2
        sync_done <= 1'b1;
        if (remain <= sjw_tq) begin                      // fedge becomes SYNC
          pres    <= 10'd0;
          seg     <= SEG_TS1;
          tqc     <= 5'd0;
          ts1_len <= ts1_rld;
          ts2_len <= ts2_rld;
          tx_pt   <= 1'b1;
        end else begin
          pres    <= tq_tick ? 10'd0 : pres + 10'd1;
          ts2_len <= ts2_len - sjw_tq[3:0];
        end
      end else begin
        if (fedge && seg == SEG_SYNC) sync_done <= 1'b1;
        pres <= tq_tick ? 10'd0 : pres + 10'd1;
        if (tq_tick) begin
          case (seg)
            SEG_SYNC: begin seg <= SEG_TS1; tqc <= 5'd0; end
            SEG_TS1: if (tqc == ts1_len - 5'd1) begin
                       sample_pt <= 1'b1;
                       sampled   <= rx;
                       sync_done <= 1'b0;
                       seg       <= SEG_TS2;
                       tqc       <= 5'd0;
                     end else tqc <= tqc + 5'd1;
            default: if ({1'b0, tqc} == {2'b0, ts2_len} - 5'd1) begin
                       seg     <= SEG_SYNC;
                       tqc     <= 5'd0;
                       ts1_len <= ts1_rld;
                       ts2_len <= ts2_rld;
                       tx_pt   <= 1'b1;
                     end else tqc <= tqc + 5'd1;
          endcase
        end
      end
    end
  end
endmodule
