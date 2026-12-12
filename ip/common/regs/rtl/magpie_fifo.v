// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// magpie_fifo -- synchronous first-word-fall-through FIFO, flop based.
//   DEPTH must be a power of two (2..256). push when full and pop when empty
//   are ignored (callers flag overrun themselves). flush empties the FIFO.
`default_nettype none
module magpie_fifo #(
    parameter integer W     = 8,
    parameter integer DEPTH = 16,
    parameter integer AW    = (DEPTH <= 2)  ? 1 : (DEPTH <= 4)  ? 2 :
                              (DEPTH <= 8)  ? 3 : (DEPTH <= 16) ? 4 :
                              (DEPTH <= 32) ? 5 : (DEPTH <= 64) ? 6 :
                              (DEPTH <= 128)? 7 : 8
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          flush,
    input  wire          push,
    input  wire [W-1:0]  wdata,
    input  wire          pop,
    output wire [W-1:0]  rdata,
    output wire          full,
    output wire          empty,
    output wire [AW:0]   level
);
    reg [W-1:0] mem [0:DEPTH-1];
    reg [AW:0]  wp, rp;

    assign level = wp - rp;
    assign empty = (wp == rp);
    assign full  = (level == DEPTH[AW:0]);
    assign rdata = mem[rp[AW-1:0]];

    wire do_push = push & ~full;
    wire do_pop  = pop  & ~empty;

    always @(posedge clk or negedge rst_n)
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

    // storage has no reset (data qualified by level)
    always @(posedge clk)
        if (do_push) mem[wp[AW-1:0]] <= wdata;
endmodule
`default_nettype wire
