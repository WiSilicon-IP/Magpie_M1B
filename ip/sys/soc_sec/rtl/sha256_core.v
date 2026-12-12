// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// sha256_core -- SHA-256 compression function (FIPS 180-4 §6.2.2), one round
// per clock. First-party design written from the FIPS 180-4 text.
//
//   start_i (1 clk, ignored while busy_o) loads a..h from h_i and the 16-word
//   message schedule from blk_i (W0 = blk_i[511:480], big-endian word order).
//   64 rounds later done_o pulses for one clock; h_o = h_i + {a..h} is valid
//   from then until the next start_i. h_i must stay stable from start_i to
//   done_o (the caller owns the chaining value; this core keeps no copy, so a
//   second user with a constant IV costs no extra state).
//   Latency: 65 clocks from start_i to done_o.
// ---------------------------------------------------------------------------
`default_nettype none
module sha256_core (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start_i,
    input  wire [255:0] h_i,      // {H0..H7}, H0 in [255:224]
    input  wire [511:0] blk_i,    // {W0..W15}
    output wire         busy_o,
    output reg          done_o,
    output wire [255:0] h_o
);
    function [31:0] rotr;
        input [31:0] x;
        input integer n;
        begin
            rotr = (x >> n) | (x << (32 - n));
        end
    endfunction

    function [31:0] kconst;
        input [5:0] t;
        begin
            case (t)
                6'd0:  kconst = 32'h428a2f98; 6'd1:  kconst = 32'h71374491;
                6'd2:  kconst = 32'hb5c0fbcf; 6'd3:  kconst = 32'he9b5dba5;
                6'd4:  kconst = 32'h3956c25b; 6'd5:  kconst = 32'h59f111f1;
                6'd6:  kconst = 32'h923f82a4; 6'd7:  kconst = 32'hab1c5ed5;
                6'd8:  kconst = 32'hd807aa98; 6'd9:  kconst = 32'h12835b01;
                6'd10: kconst = 32'h243185be; 6'd11: kconst = 32'h550c7dc3;
                6'd12: kconst = 32'h72be5d74; 6'd13: kconst = 32'h80deb1fe;
                6'd14: kconst = 32'h9bdc06a7; 6'd15: kconst = 32'hc19bf174;
                6'd16: kconst = 32'he49b69c1; 6'd17: kconst = 32'hefbe4786;
                6'd18: kconst = 32'h0fc19dc6; 6'd19: kconst = 32'h240ca1cc;
                6'd20: kconst = 32'h2de92c6f; 6'd21: kconst = 32'h4a7484aa;
                6'd22: kconst = 32'h5cb0a9dc; 6'd23: kconst = 32'h76f988da;
                6'd24: kconst = 32'h983e5152; 6'd25: kconst = 32'ha831c66d;
                6'd26: kconst = 32'hb00327c8; 6'd27: kconst = 32'hbf597fc7;
                6'd28: kconst = 32'hc6e00bf3; 6'd29: kconst = 32'hd5a79147;
                6'd30: kconst = 32'h06ca6351; 6'd31: kconst = 32'h14292967;
                6'd32: kconst = 32'h27b70a85; 6'd33: kconst = 32'h2e1b2138;
                6'd34: kconst = 32'h4d2c6dfc; 6'd35: kconst = 32'h53380d13;
                6'd36: kconst = 32'h650a7354; 6'd37: kconst = 32'h766a0abb;
                6'd38: kconst = 32'h81c2c92e; 6'd39: kconst = 32'h92722c85;
                6'd40: kconst = 32'ha2bfe8a1; 6'd41: kconst = 32'ha81a664b;
                6'd42: kconst = 32'hc24b8b70; 6'd43: kconst = 32'hc76c51a3;
                6'd44: kconst = 32'hd192e819; 6'd45: kconst = 32'hd6990624;
                6'd46: kconst = 32'hf40e3585; 6'd47: kconst = 32'h106aa070;
                6'd48: kconst = 32'h19a4c116; 6'd49: kconst = 32'h1e376c08;
                6'd50: kconst = 32'h2748774c; 6'd51: kconst = 32'h34b0bcb5;
                6'd52: kconst = 32'h391c0cb3; 6'd53: kconst = 32'h4ed8aa4a;
                6'd54: kconst = 32'h5b9cca4f; 6'd55: kconst = 32'h682e6ff3;
                6'd56: kconst = 32'h748f82ee; 6'd57: kconst = 32'h78a5636f;
                6'd58: kconst = 32'h84c87814; 6'd59: kconst = 32'h8cc70208;
                6'd60: kconst = 32'h90befffa; 6'd61: kconst = 32'ha4506ceb;
                6'd62: kconst = 32'hbef9a3f7; default: kconst = 32'hc67178f2;
            endcase
        end
    endfunction

    reg [31:0] a, b, c, d, e, f, g, h;
    reg [511:0] w;          // W[t] .. W[t+15]; w[511:480] = W[t]
    reg [5:0]  t;
    reg        busy;
    assign busy_o = busy;

    wire [31:0] w0  = w[511:480];
    wire [31:0] w1  = w[479:448];
    wire [31:0] w9  = w[223:192];
    wire [31:0] w14 = w[63:32];
    wire [31:0] s0  = rotr(w1, 7)  ^ rotr(w1, 18)  ^ (w1 >> 3);
    wire [31:0] s1  = rotr(w14, 17) ^ rotr(w14, 19) ^ (w14 >> 10);
    wire [31:0] wnew = s1 + w9 + s0 + w0;            // W[t+16]

    wire [31:0] bs1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
    wire [31:0] ch  = (e & f) ^ (~e & g);
    wire [31:0] bs0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
    wire [31:0] maj = (a & b) ^ (a & c) ^ (b & c);
    wire [31:0] t1  = h + bs1 + ch + kconst(t) + w0;
    wire [31:0] t2  = bs0 + maj;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a <= 32'h0; b <= 32'h0; c <= 32'h0; d <= 32'h0;
            e <= 32'h0; f <= 32'h0; g <= 32'h0; h <= 32'h0;
            w <= 512'h0; t <= 6'd0; busy <= 1'b0; done_o <= 1'b0;
        end else begin
            done_o <= 1'b0;
            if (!busy) begin
                if (start_i) begin
                    {a, b, c, d, e, f, g, h} <= h_i;
                    w    <= blk_i;
                    t    <= 6'd0;
                    busy <= 1'b1;
                end
            end else begin
                h <= g; g <= f; f <= e; e <= d + t1;
                d <= c; c <= b; b <= a; a <= t1 + t2;
                w <= {w[479:0], wnew};
                t <= t + 6'd1;
                if (t == 6'd63) begin
                    busy   <= 1'b0;
                    done_o <= 1'b1;
                end
            end
        end
    end

    assign h_o = {h_i[255:224] + a, h_i[223:192] + b, h_i[191:160] + c, h_i[159:128] + d,
                  h_i[127:96]  + e, h_i[95:64]    + f, h_i[63:32]    + g, h_i[31:0]     + h};
endmodule
`default_nettype wire
