// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_soc_mem_t28 -- unit testbench for soc_mem_t28 (behavioural bank models)
//   Part A: register bus, SRAM 128 KB (4 x 8192 banks) and ROM 16 KB, against
//           a reference array; random byte-strobed writes, bank-hopping reads,
//           read-after-write, INIT_HEX slicing across banks, ROM write -> err.
//   Part B: end to end through axi4_to_reg #(.READ_LATENCY(1)): single beats,
//           INCR bursts, WSTRB, ROM write -> SLVERR, back-to-back R/W.
`timescale 1ns/1ps
`default_nettype none
module tb_soc_mem_t28;
    localparam integer SW = 32768, RW = 4096;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    int errors = 0, checks = 0;
    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp, input string tag);
        checks++;
        if (got !== exp) begin
            errors++;
            if (errors < 20) $display("[%0t] FAIL %s got=%08h exp=%08h", $time, tag, got, exp);
        end
    endtask

    function automatic logic [31:0] pat(input int i, input int seed);
        return (i * 32'h9E37_79B9) ^ seed;
    endfunction

    // ------------------------------------------------------------ Part A DUTs
    logic        s_en = 0, r_en = 0;
    logic [31:0] s_addr = 0, r_addr = 0, s_wdata = 0;
    logic [3:0]  s_wstrb = 0, r_wstrb = 0;
    wire  [31:0] s_rdata, r_rdata;
    wire         s_err, r_err;

    soc_mem_t28 #(.WORDS(SW), .BANK_WORDS(8192), .READ_ONLY(0), .INIT_HEX("sram_init.hex")) u_sram (
        .clk(clk), .en(s_en), .addr(s_addr), .wstrb(s_wstrb), .wdata(s_wdata), .rdata(s_rdata), .err(s_err));
    soc_mem_t28 #(.WORDS(RW), .BANK_WORDS(RW), .READ_ONLY(1), .INIT_HEX("rom_init.hex")) u_rom (
        .clk(clk), .en(r_en), .addr(r_addr), .wstrb(r_wstrb), .wdata(32'hDEAD_BEEF), .rdata(r_rdata), .err(r_err));

    logic [31:0] ref_s [0:SW-1];

    // one register-bus access; returns read data (sampled 1 cycle later) and err
    task automatic sram_acc(input logic [31:0] a, input logic [3:0] st, input logic [31:0] d,
                            output logic [31:0] q, output logic e);
        @(negedge clk);
        s_en = 1; s_addr = a; s_wstrb = st; s_wdata = d;
        #1 e = s_err;
        @(negedge clk);
        s_en = 0; s_wstrb = 0;
        q = s_rdata;
    endtask

    // ------------------------------------------------------------ Part B DUT
    localparam integer IDW = 4;
    logic [IDW-1:0] awid = 0, arid = 0;
    logic [31:0] awaddr = 0, araddr = 0, wdata = 0;
    logic [7:0]  awlen = 0, arlen = 0;
    logic [1:0]  awburst = 2'b01, arburst = 2'b01;
    logic        awvalid = 0, wvalid = 0, wlast = 0, bready = 0, arvalid = 0, rready = 0;
    logic [3:0]  wstrb = 0;
    wire         awready, wready, bvalid, arready, rvalid, rlast;
    wire [IDW-1:0] bid, rid;
    wire [1:0]   bresp, rresp;
    wire [31:0]  rdata;
    wire         m_en, m_err;
    wire [31:0]  m_addr, m_wdata, m_rdata;
    wire [3:0]   m_wstrb;
    logic        sel_rom = 0;          // routes the AXI port to the SRAM or ROM wrapper
    wire  [31:0] b_rdata_s, b_rdata_r;
    wire         b_err_s, b_err_r;

    axi4_to_reg #(.IDW(IDW), .READ_LATENCY(1)) u_a2r (
        .clk(clk), .rst_n(rst_n),
        .s_axi_awid(awid), .s_axi_awaddr(awaddr), .s_axi_awlen(awlen), .s_axi_awsize(3'd2), .s_axi_awburst(awburst),
        .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(wlast), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_arid(arid), .s_axi_araddr(araddr), .s_axi_arlen(arlen), .s_axi_arsize(3'd2), .s_axi_arburst(arburst),
        .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rid(rid), .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rlast(rlast),
        .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .reg_en(m_en), .reg_addr(m_addr), .reg_wstrb(m_wstrb), .reg_wdata(m_wdata),
        .reg_rdata(m_rdata), .reg_err(m_err),
        .reg_busy(1'b0), .reg_rhold(1'b0), .reg_rerr(1'b0));

    soc_mem_t28 #(.WORDS(SW), .BANK_WORDS(8192), .READ_ONLY(0)) u_b_sram (
        .clk(clk), .en(m_en & ~sel_rom), .addr(m_addr), .wstrb(m_wstrb), .wdata(m_wdata),
        .rdata(b_rdata_s), .err(b_err_s));
    soc_mem_t28 #(.WORDS(RW), .BANK_WORDS(RW), .READ_ONLY(1), .INIT_HEX("rom_init.hex")) u_b_rom (
        .clk(clk), .en(m_en & sel_rom), .addr(m_addr), .wstrb(m_wstrb), .wdata(m_wdata),
        .rdata(b_rdata_r), .err(b_err_r));
    assign m_rdata = sel_rom ? b_rdata_r : b_rdata_s;
    assign m_err   = sel_rom ? b_err_r : b_err_s;

    task automatic axi_write(input logic [31:0] a, input logic [31:0] d[$], input logic [3:0] st[$],
                             output logic [1:0] resp);
        @(posedge clk); #1;
        awaddr = a; awlen = d.size() - 1; awburst = 2'b01; awid = $urandom; awvalid = 1;
        do @(posedge clk); while (!awready); #1 awvalid = 0;
        foreach (d[i]) begin
            wdata = d[i]; wstrb = st[i]; wlast = (i == d.size() - 1); wvalid = 1;
            do @(posedge clk); while (!wready); #1;
        end
        wvalid = 0; wlast = 0; bready = 1;
        do @(posedge clk); while (!bvalid);
        resp = bresp; #1 bready = 0;
    endtask

    task automatic axi_read(input logic [31:0] a, input int n, output logic [31:0] q[$], output logic [1:0] resp);
        int k;
        q.delete(); resp = 2'b00;
        @(posedge clk); #1;
        araddr = a; arlen = n - 1; arburst = 2'b01; arid = $urandom; arvalid = 1;
        do @(posedge clk); while (!arready); #1 arvalid = 0;
        rready = 1;
        for (k = 0; k < n; k++) begin
            do @(posedge clk); while (!rvalid);
            q.push_back(rdata);
            if (rresp != 2'b00) resp = rresp;
            if ((k == n - 1) && !rlast) begin errors++; $display("FAIL rlast missing"); end
        end
        #1 rready = 0;
    endtask

    // ------------------------------------------------------------ sequence
    initial begin
        logic [31:0] q, d;
        logic e;
        logic [1:0] resp;
        logic [31:0] qs[$], ds[$];
        logic [3:0]  ss[$];
        int a;
        for (int i = 0; i < SW; i++) ref_s[i] = pat(i, 32'h5A5A_0000);
        repeat (3) @(posedge clk);
        rst_n = 1;

        // A1: INIT_HEX slicing - first/last word of every bank, ROM content
        for (int b = 0; b < 4; b++) for (int j = 0; j < 4; j++) begin
            a = b * 8192 + ((j < 2) ? j : 8188 + j);
            sram_acc(a * 4, 4'h0, 0, q, e);
            expect_eq(q, ref_s[a], $sformatf("sram init word %0d", a));
        end
        for (int i = 0; i < RW; i += 97) begin
            @(negedge clk); r_en = 1; r_addr = i * 4; r_wstrb = 0;
            @(negedge clk); r_en = 0;
            expect_eq(r_rdata, pat(i, 32'hC0DE_0000), $sformatf("rom word %0d", i));
        end

        // A2: random writes / reads with byte strobes, all banks
        for (int n = 0; n < 4000; n++) begin
            logic [3:0] st;
            a = $urandom_range(SW - 1);
            if (n % 8 == 0) a = (n / 8) % 4 * 8192 + $urandom_range(3);   // bank edges
            st = $urandom_range(3) == 0 ? 4'h0 : 4'($urandom);
            d = $urandom;
            sram_acc(a * 4, st, d, q, e);
            expect_eq(e, 0, "sram err");
            if (st == 4'h0) expect_eq(q, ref_s[a], $sformatf("sram rd %0d", a));
            else for (int bt = 0; bt < 4; bt++) if (st[bt]) ref_s[a][bt*8 +: 8] = d[bt*8 +: 8];
        end
        // A3: read after write to the same word, and bank-hopping read pairs
        for (int n = 0; n < 200; n++) begin
            a = $urandom_range(SW - 1); d = $urandom;
            sram_acc(a * 4, 4'hF, d, q, e); ref_s[a] = d;
            sram_acc(a * 4, 4'h0, 0, q, e);
            expect_eq(q, d, "read after write");
        end
        for (int n = 0; n < 200; n++) begin   // back-to-back reads, different banks
            int a1 = $urandom_range(SW - 1), a2 = (a1 + 8192 * (1 + $urandom_range(2))) % SW;
            @(negedge clk); s_en = 1; s_addr = a1 * 4; s_wstrb = 0;
            @(negedge clk); s_addr = a2 * 4;
            expect_eq(s_rdata, ref_s[a1], "b2b read 1");
            @(negedge clk); s_en = 0;
            expect_eq(s_rdata, ref_s[a2], "b2b read 2");
        end
        // A4: rdata holds after a read while idle / during writes elsewhere
        a = 1234; sram_acc(a * 4, 4'h0, 0, q, e);
        repeat (3) @(negedge clk);
        expect_eq(s_rdata, ref_s[a], "rdata held while idle");
        // A5: ROM write -> err, content unchanged
        @(negedge clk); r_en = 1; r_addr = 32'h40; r_wstrb = 4'hF;
        #1 expect_eq(r_err, 1, "rom write err");
        @(negedge clk); r_en = 1; r_wstrb = 0; #1 expect_eq(r_err, 0, "rom read no err");
        @(negedge clk); r_en = 0;
        expect_eq(r_rdata, pat(16, 32'hC0DE_0000), "rom unchanged after write");

        // B1: AXI single beats and bursts on the SRAM
        sel_rom = 0;
        for (int n = 0; n < 50; n++) begin
            int len = 1 + $urandom_range(7);
            a = $urandom_range(SW / 1024 - 1) * 1024 + $urandom_range(1024 - 8);
            ds.delete(); ss.delete();
            for (int k = 0; k < len; k++) begin ds.push_back($urandom); ss.push_back(4'hF); end
            axi_write(a * 4, ds, ss, resp);
            expect_eq(resp, 2'b00, "axi write OKAY");
            axi_read(a * 4, len, qs, resp);
            expect_eq(resp, 2'b00, "axi read OKAY");
            for (int k = 0; k < len; k++) expect_eq(qs[k], ds[k], $sformatf("axi burst beat %0d", k));
        end
        // B2: AXI byte strobes
        ds = '{32'h1111_1111}; ss = '{4'hF}; axi_write(32'h100, ds, ss, resp);
        ds = '{32'hAABB_CCDD}; ss = '{4'b0101}; axi_write(32'h100, ds, ss, resp);
        axi_read(32'h100, 1, qs, resp);
        expect_eq(qs[0], 32'h11BB_11DD, "axi wstrb merge");
        // B3: ROM through AXI: read OKAY with content, write SLVERR
        sel_rom = 1;
        axi_read(32'h0, 4, qs, resp);
        expect_eq(resp, 2'b00, "rom axi read OKAY");
        for (int k = 0; k < 4; k++) expect_eq(qs[k], pat(k, 32'hC0DE_0000), "rom axi burst");
        ds = '{32'h0}; ss = '{4'hF}; axi_write(32'h8, ds, ss, resp);
        expect_eq(resp, 2'b10, "rom axi write SLVERR");
        axi_read(32'h8, 1, qs, resp);
        expect_eq(qs[0], pat(2, 32'hC0DE_0000), "rom unchanged via axi");

        $display("TB_RESULT: %s soc_mem_t28 checks=%0d err=%0d", errors == 0 ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin #20ms; $display("TB_RESULT: FAIL soc_mem_t28 timeout"); $finish; end
endmodule
`default_nettype wire
