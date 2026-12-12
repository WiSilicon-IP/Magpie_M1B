// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// i2c_bfm.sv : behavioural I2C slave (EEPROM-like) and master models
//   (Magpie_M1A dv, written from the I2C bus specification only)
//   Lines are open drain: the models drive *_low = 1 to pull a line down.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

// ---------------------------------------------------------------- slave
//  write: [addr+W] [ptr] [d0] [d1] ...   -> mem[ptr++] = d
//  read : [addr+R] -> mem[ptr++] ...
module i2c_slave_bfm #(parameter logic [6:0] ADDR = 7'h50) (
  input  wire  scl,
  input  wire  sda,
  output logic scl_low,
  output logic sda_low
);
  logic [7:0] mem [0:255];
  logic [7:0] ptr = 0;
  realtime    stretch = 0ns;      // hold SCL low this long after each ACK
  int         nack_after = -1;    // NACK the n-th data byte of a write (-1 = never)
  int         n_addr = 0, n_wr = 0, n_rd = 0, n_start = 0, n_stop = 0;

  initial begin
    scl_low = 0; sda_low = 0;
    foreach (mem[i]) mem[i] = i[7:0] ^ 8'hA5;
  end

  task automatic rx_byte(output logic [7:0] b);
    for (int i = 7; i >= 0; i--) begin
      @(posedge scl); b[i] = sda;
    end
    @(negedge scl);
  endtask

  task automatic do_stretch();
    if (stretch > 0ns) begin scl_low = 1; #(stretch); scl_low = 0; end
  endtask

  task automatic xact();
    logic [7:0] a, d;
    int nb = 0;
    bit ack;
    rx_byte(a);
    if (a[7:1] != ADDR) return;                  // not us
    n_addr++;
    #50ns sda_low = 1;                           // ACK
    do_stretch();
    @(negedge scl); #50ns sda_low = 0;
    if (!a[0]) begin                             // master writes
      forever begin
        rx_byte(d);
        if (nb == 0) ptr = d; else begin mem[ptr] = d; ptr++; n_wr++; end
        nb++;
        if (nack_after >= 0 && nb > nack_after) return;   // leave SDA released = NACK
        #50ns sda_low = 1;
        do_stretch();
        @(negedge scl); #50ns sda_low = 0;
      end
    end else begin                               // master reads
      forever begin
        d = mem[ptr]; ptr++; n_rd++;
        for (int i = 7; i >= 0; i--) begin
          sda_low = ~d[i];
          @(negedge scl); #50ns;
        end
        sda_low = 0;
        @(posedge scl); ack = ~sda;
        @(negedge scl); #50ns;
        if (!ack) return;
      end
    end
  endtask

  // START / STOP detection restarts the transaction process
  event ev_start, ev_stop;
  int last_ev = 0;                               // 1 = START, 2 = STOP
  always @(negedge sda) if (scl === 1'b1) begin n_start++; last_ev = 1; -> ev_start; end
  always @(posedge sda) if (scl === 1'b1) begin n_stop++;  last_ev = 2; -> ev_stop;  end

  initial begin
    forever begin
      if (last_ev != 1) @(ev_start or ev_stop);
      if (last_ev == 1) begin
        fork : f_x
          begin xact(); @(ev_stop or ev_start); end
          begin @(ev_stop or ev_start); end
        join_any
        disable f_x;
        sda_low = 0; scl_low = 0;
      end
    end
  end
endmodule

// ---------------------------------------------------------------- master
module i2c_master_bfm (
  input  wire  scl,
  input  wire  sda,
  output logic scl_low,
  output logic sda_low
);
  realtime thalf = 1000ns;
  // protocol monitor: SDA must not change while SCL is high, except for the
  // START / STOP conditions this model generates itself
  bit cond_ok = 0, active = 0;
  int n_viol = 0;
  always @(sda) if (active && !cond_ok && scl === 1'b1) begin
    n_viol++;
    $display("[%0t] I2C_BFM ERROR: SDA changed to %b while SCL high (spurious START/STOP)", $realtime, sda);
  end
  realtime t_sda = 0, tsu_min = 100ns;
  always @(sda) t_sda = $realtime;
  always @(posedge scl) if (active && !cond_ok && ($realtime - t_sda) < tsu_min) begin
    n_viol++;
    $display("[%0t] I2C_BFM ERROR: SDA changed %0t before SCL rise (t_SU;DAT < %0t)", $realtime, $realtime - t_sda, tsu_min);
  end
  initial begin scl_low = 0; sda_low = 0; end

  task automatic scl_high();               // release SCL and honour stretching
    scl_low = 0;
    wait (scl === 1'b1);
    #(thalf);
  endtask

  task automatic start();
    cond_ok = 1;
    sda_low = 0; #(thalf/2);
    scl_high();
    sda_low = 1; #(thalf);
    scl_low = 1; #(thalf/2);
    cond_ok = 0; active = 1;
  endtask

  task automatic stop();
    sda_low = 1; #(thalf/2);
    cond_ok = 1;
    scl_high();
    sda_low = 0; #(thalf);
    active = 0; cond_ok = 0;
  endtask

  task automatic wr(input logic [7:0] b, output bit ack);
    for (int i = 7; i >= 0; i--) begin
      sda_low = ~b[i]; #(thalf/2);
      scl_high();
      scl_low = 1; #(thalf/2);
    end
    sda_low = 0; #(thalf/2);
    scl_low = 0; wait (scl === 1'b1); #(thalf/2);
    ack = ~sda;
    #(thalf/2);
    scl_low = 1; #(thalf/2);
  endtask

  task automatic rd(input bit ack, output logic [7:0] b);
    sda_low = 0;
    for (int i = 7; i >= 0; i--) begin
      #(thalf/2);
      scl_low = 0; wait (scl === 1'b1); #(thalf/2);
      b[i] = sda;
      #(thalf/2);
      scl_low = 1;
      #(thalf/2);
    end
    sda_low = ack; #(thalf/2);
    scl_high();
    scl_low = 1; #(thalf/2);
    sda_low = 0;
  endtask
endmodule
