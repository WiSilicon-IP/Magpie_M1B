// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_sha256_core -- chains padded blocks through sha256_core and compares each
// digest with hashlib (vectors from gen_sha_vectors.py). Also checks that
// start_i is ignored while busy and the 65-clock latency.
`timescale 1ns/1ps
module tb_sha256_core;
    localparam [255:0] IV = {32'h6a09e667, 32'hbb67ae85, 32'h3c6ef372, 32'ha54ff53a,
                             32'h510e527f, 32'h9b05688c, 32'h1f83d9ab, 32'h5be0cd19};
    reg clk = 0, rst_n = 0, start = 0;
    reg [255:0] hreg;
    reg [511:0] blk;
    wire busy, done;
    wire [255:0] hout;
    always #1 clk = ~clk;

    sha256_core dut (.clk(clk), .rst_n(rst_n), .start_i(start), .h_i(hreg),
                     .blk_i(blk), .busy_o(busy), .done_o(done), .h_o(hout));

    integer fd, nmsg, nblk, m, b, errors = 0, lat, r;
    reg [255:0] exp;
    initial begin
        fd = $fopen("sha_vectors.hex", "r");
        if (fd == 0) $fatal(1, "no sha_vectors.hex");
        r = $fscanf(fd, "%h", nmsg);
        repeat (3) @(posedge clk);
        rst_n = 1;
        @(posedge clk);
        for (m = 0; m < nmsg; m = m + 1) begin
            r = $fscanf(fd, "%h", nblk);
            hreg = IV;
            for (b = 0; b < nblk; b = b + 1) begin
                r = $fscanf(fd, "%h", blk);
                @(negedge clk) start = 1;
                @(negedge clk) start = 0;
                lat = 1;
                // a start pulse while busy must be ignored
                if (b == 0 && m == 1) begin
                    @(negedge clk) start = 1; blk = ~blk;
                    @(negedge clk) start = 0; blk = ~blk;
                    lat = lat + 2;
                end
                while (!done) begin @(negedge clk); lat = lat + 1; end
                if (lat != 65) begin
                    errors = errors + 1;
                    $display("FAIL msg %0d blk %0d latency %0d (exp 65)", m, b, lat);
                end
                hreg = hout;
                @(negedge clk);
                if (busy) begin errors = errors + 1; $display("FAIL busy after done"); end
            end
            r = $fscanf(fd, "%h", exp);
            if (hreg !== exp) begin
                errors = errors + 1;
                $display("FAIL msg %0d: got %h exp %h", m, hreg, exp);
            end
        end
        if (errors == 0) $display("PASS tb_sha256_core: %0d messages", nmsg);
        else $display("FAIL tb_sha256_core: %0d errors", errors);
        $finish;
    end
    initial begin #2000000; $display("FAIL timeout"); $finish; end
endmodule
