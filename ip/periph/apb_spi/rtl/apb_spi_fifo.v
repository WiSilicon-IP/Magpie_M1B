// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// -----------------------------------------------------------------------------
// apb_spi_fifo : synchronous show-ahead FIFO (Magpie_M1A, clean-room)
//   DEPTH must be a power of two (>= 2).
// -----------------------------------------------------------------------------
module apb_spi_fifo #(
  parameter DW    = 32,
  parameter DEPTH = 8,
  parameter AW    = 3      // log2(DEPTH)
) (
  input  wire          clk,
  input  wire          rst_n,
  input  wire          flush,
  input  wire          push,
  input  wire [DW-1:0] wdata,
  input  wire          pop,
  output wire [DW-1:0] rdata,
  output wire          empty,
  output wire          full,
  output wire [AW:0]   level
);
  reg [DW-1:0] mem [0:DEPTH-1];
  reg [AW:0]   wp, rp;

  assign level = wp - rp;
  assign empty = (wp == rp);
  assign full  = (wp[AW] != rp[AW]) && (wp[AW-1:0] == rp[AW-1:0]);
  assign rdata = mem[rp[AW-1:0]];

  wire do_push = push && !full;
  wire do_pop  = pop  && !empty;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wp <= {(AW+1){1'b0}};
      rp <= {(AW+1){1'b0}};
    end else if (flush) begin
      wp <= {(AW+1){1'b0}};
      rp <= {(AW+1){1'b0}};
    end else begin
      if (do_push) wp <= wp + 1'b1;
      if (do_pop)  rp <= rp + 1'b1;
    end
  end

  // storage has no reset (area); contents are don't-care while empty
  always @(posedge clk) begin
    if (do_push && !flush) mem[wp[AW-1:0]] <= wdata;
  end
endmodule
