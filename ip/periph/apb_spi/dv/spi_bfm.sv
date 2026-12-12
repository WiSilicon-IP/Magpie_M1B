// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// spi_bfm.sv : behavioural SPI slave and master models (Magpie_M1A dv)
//   Written from the SPI mode definitions only; independent of the RTL.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

// ---------------------------------------------------------------- slave model
module spi_slave_bfm (
  input  logic sck,
  input  logic cs_n,
  input  logic mosi,
  output logic miso,
  output logic miso_en
);
  bit          cpol = 0, cpha = 0, lsbf = 0;
  int          nbits = 8;
  logic [31:0] txq[$];       // words to return
  logic [31:0] rxq[$];       // words received
  logic [31:0] tsr, rsr;
  int          bi;

  assign miso_en = ~cs_n;

  function automatic logic pick(logic [31:0] w, int i);
    return lsbf ? w[i] : w[nbits-1-i];
  endfunction

  task automatic load();
    tsr = (txq.size() > 0) ? txq.pop_front() : 32'h0;
    bi  = 0;
    rsr = 0;
  endtask

  initial miso = 1'b0;

  always @(negedge cs_n) begin
    load();
    if (!cpha) miso <= pick(tsr, 0);
  end

  // leading edge = transition away from the idle level
  always @(posedge sck or negedge sck) begin
    if (!cs_n) begin
      automatic bit lead = (sck != cpol);
      if (lead ^ cpha) begin                    // sample
        if (lsbf) rsr[bi] = mosi; else rsr[nbits-1-bi] = mosi;
        bi++;
        if (bi == nbits) begin
          rxq.push_back(rsr);
          load();
        end
      end else begin                            // drive
        if (!cpha) begin
          if (bi != 0) miso <= pick(tsr, bi);
          else         miso <= pick(tsr, 0);    // first bit of next frame
        end else       miso <= pick(tsr, bi);
      end
    end
  end
endmodule

// ---------------------------------------------------------------- master model
module spi_master_bfm (
  output logic sck,
  output logic cs_n,
  output logic mosi,
  input  logic miso,
  output logic active
);
  bit          cpol = 0, cpha = 0, lsbf = 0;
  int          nbits = 8;
  realtime     thalf = 100ns;

  initial begin sck = 0; cs_n = 1; mosi = 0; active = 0; end

  function automatic logic pick(logic [31:0] w, int i);
    return lsbf ? w[i] : w[nbits-1-i];
  endfunction

  task automatic idle();
    sck = cpol;
  endtask

  // transfer n words inside one CS assertion
  task automatic xfer(input logic [31:0] tx[], output logic [31:0] rx[]);
    rx = new[tx.size()];
    active = 1;
    sck = cpol;
    #(thalf);
    cs_n = 0;
    foreach (tx[w]) begin
      logic [31:0] r = 0;
      if (!cpha) mosi = pick(tx[w], 0);
      #(thalf);
      for (int i = 0; i < nbits; i++) begin
        // leading edge
        sck = ~cpol;
        if (!cpha) begin if (lsbf) r[i] = miso; else r[nbits-1-i] = miso; end
        else mosi = pick(tx[w], i);
        #(thalf);
        // trailing edge
        sck = cpol;
        if (cpha) begin if (lsbf) r[i] = miso; else r[nbits-1-i] = miso; end
        else if (i != nbits-1) mosi = pick(tx[w], i+1);
        #(thalf);
      end
      rx[w] = r;
    end
    cs_n = 1;
    #(thalf);
    active = 0;
  endtask
endmodule
