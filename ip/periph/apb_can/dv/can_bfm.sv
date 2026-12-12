// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// can_bfm.sv : behavioural CAN node + bus monitor (Magpie_M1A dv)
//   Written from the CAN 2.0 frame definition only; independent of the RTL.
//   can_bus_wand : wired-AND bus of N transmitters (dominant = 0)
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

package can_pkg;
  typedef struct {
    logic [28:0] id;       // standard id in [28:18]
    bit          ide;
    bit          rtr;
    logic [3:0]  dlc;
    logic [7:0]  data[8];
  } can_frame_t;

  function automatic logic [14:0] crc15(bit bits[$]);
    logic [14:0] c = 0;
    foreach (bits[i]) begin
      bit fb = bits[i] ^ c[14];
      c = {c[13:0], 1'b0};
      if (fb) c ^= 15'h4599;
    end
    return c;
  endfunction

  // unstuffed bits SOF .. last data bit
  function automatic void raw_bits(can_frame_t f, ref bit q[$]);
    int nb = f.rtr ? 0 : ((f.dlc > 8) ? 8 : f.dlc);
    q.delete();
    q.push_back(0);                                         // SOF
    for (int i = 28; i >= 18; i--) q.push_back(f.id[i]);
    if (!f.ide) begin
      q.push_back(f.rtr); q.push_back(0); q.push_back(0);   // RTR IDE r0
    end else begin
      q.push_back(1); q.push_back(1);                       // SRR IDE
      for (int i = 17; i >= 0; i--) q.push_back(f.id[i]);
      q.push_back(f.rtr); q.push_back(0); q.push_back(0);   // RTR r1 r0
    end
    for (int i = 3; i >= 0; i--) q.push_back(f.dlc[i]);
    for (int b = 0; b < nb; b++)
      for (int i = 7; i >= 0; i--) q.push_back(f.data[b][i]);
  endfunction

  // full stuffed bit stream SOF..CRC (stuffed) + CRCdel ACK ACKdel EOF
  function automatic void frame_bits(can_frame_t f, ref bit s[$], ref int ack_idx);
    bit q[$];
    logic [14:0] c;
    int run = 0;
    bit last = 1;
    raw_bits(f, q);
    c = crc15(q);
    for (int i = 14; i >= 0; i--) q.push_back(c[i]);
    s.delete();
    foreach (q[i]) begin
      s.push_back(q[i]);
      if (i == 0 || q[i] == last) run++; else run = 1;
      last = q[i];
      if (run == 5) begin s.push_back(~last); last = ~last; run = 1; end
    end
    s.push_back(1);                  // CRC delimiter
    ack_idx = s.size();
    s.push_back(1);                  // ACK slot (sent recessive)
    s.push_back(1);                  // ACK delimiter
    repeat (7) s.push_back(1);       // EOF
  endfunction

  function automatic string fstr(can_frame_t f);
    string s;
    int nb = f.rtr ? 0 : ((f.dlc > 8) ? 8 : f.dlc);
    s = $sformatf("%s id=%h rtr=%0d dlc=%0d data=", f.ide ? "EXT" : "STD",
                  f.ide ? f.id : f.id[28:18], f.rtr, f.dlc);
    for (int i = 0; i < nb; i++) s = {s, $sformatf("%02h", f.data[i])};
    return s;
  endfunction

  function automatic bit same(can_frame_t a, can_frame_t b);
    int nb = a.rtr ? 0 : ((a.dlc > 8) ? 8 : a.dlc);
    if (a.ide != b.ide || a.rtr != b.rtr || a.dlc != b.dlc) return 0;
    if (a.ide ? (a.id != b.id) : (a.id[28:18] != b.id[28:18])) return 0;
    for (int i = 0; i < nb; i++) if (a.data[i] != b.data[i]) return 0;
    return 1;
  endfunction
endpackage

// ---------------------------------------------------------------- wired AND
module can_bus_wand #(parameter N = 2) (input wire [N-1:0] tx, output wire bus);
  assign bus = &tx;
endmodule

// ---------------------------------------------------------------- node
module can_bfm_node (
  input  wire  bus,
  output logic tx
);
  import can_pkg::*;
  realtime tbit = 1000ns;
  initial tx = 1'b1;

  // transmit one frame (no arbitration: caller ensures the bus is free)
  task automatic send(can_frame_t f, output bit acked);
    bit s[$];
    int ai;
    frame_bits(f, s, ai);
    acked = 0;
    foreach (s[i]) begin
      tx = s[i];
      #(tbit * 0.7);
      if (i == ai) acked = (bus === 1'b0);
      #(tbit * 0.3);
    end
    tx = 1'b1;
    #(tbit * 3);                     // intermission
  endtask

  // drive the bus dominant for n bit times (error injection)
  task automatic force_dom(realtime t);
    tx = 1'b0; #(t); tx = 1'b1;
  endtask
endmodule

// ---------------------------------------------------------------- monitor
module can_monitor (input wire bus);
  import can_pkg::*;
  realtime    tbit = 1000ns;
  can_frame_t frames[$];       // correctly framed, CRC-good
  int         n_ok = 0, n_bad = 0, n_noack = 0;
  realtime    anchor;
  bit         in_frame = 0;

  int kk;
  always @(negedge bus) begin
    if (in_frame) begin
      // re-anchor to the nearest bit boundary
      kk = $rtoi((($realtime - anchor) / tbit) + 0.5);
      anchor = $realtime - kk * tbit;
    end
  end

  task automatic wait_idle();
    int n = 0;
    while (n < 11) begin
      #(tbit);
      if (bus === 1'b1) n++; else n = 0;
    end
  endtask

  initial begin
    #1;
    wait_idle();
    forever begin
      bit raw[$];
      bit b, last;
      int run, k, nb, need, phase, d;
      can_frame_t f;
      logic [14:0] crc_rx;
      int err;
      @(negedge bus);
      anchor = $realtime; in_frame = 1;
      k = 0; run = 1; last = 0; err = 0;
      raw.delete(); raw.push_back(0);
      need = 0;
      // collect destuffed bits until the CRC is complete
      forever begin
        k++;
        #((anchor + (k + 0.65) * tbit) - $realtime);
        b = bus;
        if (run == 5) begin                      // stuff bit
          if (b == last) begin err = 1; break; end
          run = 1; last = b; continue;
        end
        if (b == last) run++; else run = 1;
        last = b;
        raw.push_back(b);
        // decide the frame length once the control field is known
        if (raw.size() >= 14) begin
          if (raw[13] == 0) begin                // IDE = 0 : standard
            if (raw.size() == 19) begin
              d = {raw[15], raw[16], raw[17], raw[18]};
              nb = raw[12] ? 0 : (d > 8 ? 8 : d);
              need = 19 + nb * 8 + 15;
            end
          end else if (raw.size() == 39) begin   // extended
            d = {raw[35], raw[36], raw[37], raw[38]};
            nb = raw[32] ? 0 : (d > 8 ? 8 : d);
            need = 39 + nb * 8 + 15;
          end
        end
        if (need != 0 && raw.size() == need) break;
      end
      if (!err) begin
        bit body[$];
        body.delete();
        for (int i = 0; i < need - 15; i++) body.push_back(raw[i]);
        for (int i = 0; i < 15; i++) crc_rx[14 - i] = raw[need - 15 + i];
        if (crc_rx !== crc15(body)) begin err = 2; $display("MON crc_rx=%h calc=%h body=%0d", crc_rx, crc15(body), body.size()); end
      end
      if (!err) begin
        // CRC delimiter (may be preceded by a stuff bit)
        k++; #((anchor + (k + 0.65) * tbit) - $realtime);
        if (run == 5) begin k++; #((anchor + (k + 0.65) * tbit) - $realtime); end
        if (bus !== 1'b1) err = 3;
        k++; #((anchor + (k + 0.65) * tbit) - $realtime);
        if (bus !== 1'b0) n_noack++;
        f.ide = raw[13];
        f.id  = 0;
        for (int i = 0; i < 11; i++) f.id[28 - i] = raw[1 + i];
        if (f.ide) begin
          for (int i = 0; i < 18; i++) f.id[17 - i] = raw[14 + i];
          f.rtr = raw[32];
          f.dlc = {raw[35], raw[36], raw[37], raw[38]};
          phase = 39;
        end else begin
          f.rtr = raw[12];
          f.dlc = {raw[15], raw[16], raw[17], raw[18]};
          phase = 19;
        end
        for (int bb = 0; bb < 8; bb++) f.data[bb] = 0;
        for (int bb = 0; bb < nb; bb++)
          for (int i = 0; i < 8; i++) f.data[bb][7 - i] = raw[phase + bb * 8 + i];
      end
      in_frame = 0;
      if (err) begin n_bad++; if (n_bad < 4) begin string s; s = ""; foreach (raw[i]) s = {s, raw[i] ? "1" : "0"}; $display("[%0t] MON bad frame err=%0d need=%0d raw=%s", $realtime, err, need, s); end end
      else begin n_ok++; frames.push_back(f); end
      wait_idle();
    end
  end
endmodule
