// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// magpie_sync2 -- 2-flop synchronizer for asynchronous single-bit inputs.
// Each bit is synchronized independently: use only for bits that are not
// required to be coherent with each other (GPIO pins, UART RX line).
`default_nettype none
module magpie_sync2 #(
    parameter integer W     = 1,
    parameter [W-1:0] RESET = {W{1'b0}}
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    reg [W-1:0] s1, s2;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            s1 <= RESET;
            s2 <= RESET;
        end else begin
            s1 <= d;
            s2 <= s1;
        end
    assign q = s2;
endmodule
`default_nettype wire
