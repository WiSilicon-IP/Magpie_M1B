// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// ---------------------------------------------------------------------------
// tb_xip_qspi.sv -- unit testbench of xip_qspi against the Macronix
// MX66U2G45G vendor behavioural model (not part of the repository: fetched
// by dv/run_unit.sh into dv/vendor/, gitignored). Power-up and the flash
// connection follow the vendor's example_tb (tVSL wait, SIO0..3 wiring,
// 4-byte-address-only part); everything else is our own.
//
// Tests (TB_RESULT: PASS/FAIL at the end, per-test lines "T<n> ...")
//   T0  register reset values / RW / decode (regtool include)
//   T1  default READ 03h 1-1-1: single-word reads (blind exit first)
//   T2  random AXI bursts (FIXED/INCR/WRAP, sizes, back-pressure) vs image
//   T3  sequential INCR8 line fills: stream held open (CNT_SEQ)
//   T4  direct mode: RDID, WREN + WRSR (QE=1), RDSR polling
//   T5  4READ EBh 1-4-4 + performance enhance (A5h), SCK = clk/2, RXDLY=1
//   T6  direct mode while in enhance mode: exit sequence, sector erase,
//       page program, XIP read-back of the new contents, xip_inv_o pulse
//   T7  memory-mapped reads during direct mode: immediate error/illegal word
//   T8  direct-mode inactivity time-out: automatic exit + interrupt
//   T9  configuration change while in enhance mode (back to 03h), XOFS
//   T10 HOLD = 0 (no stream hold), writes answered with SLVERR
// ---------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_xip_qspi #(parameter LINE_CRC = 0);

    localparam real TCLK = 5.0;                 // 200 MHz
    localparam int  IMG  = 64 * 1024;           // image bytes at flash 0 (window 0)
    localparam int  IMG2 = 'h10000;             // second image at flash 0x10000 (XOFS test)

    logic clk = 1'b0, rst_n = 1'b0;
    always #(TCLK/2) clk = ~clk;

    // ---------------------------------------------------------------- APB
    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(rst_n));

    // ---------------------------------------------------------------- AXI
    logic [3:0]  arid = 0, rid, awid = 0, bid;
    logic [31:0] araddr = 0, rdata;
    logic [7:0]  arlen = 0;
    logic [2:0]  arsize = 2, arprot = 0;
    logic [1:0]  arburst = 1, rresp, bresp;
    logic        arvalid = 0, arready, rvalid, rready = 0, rlast;
    logic        awvalid = 0, awready, wvalid = 0, wready, wlast = 0, bvalid, bready = 0;

    // ---------------------------------------------------------------- pins / flash
    wire       sck, cs_n, irq, dmode_o, inv_o, ierr;
    wire [3:0] io_o, io_oe;
    tri1 [3:0] io;
    logic       cfg_lock = 1'b0;                 // T15: SYSCTL safety lock
    logic [3:0] glitch = 4'h0;                  // T14: transient input error injection
    wire  [3:0] io_in = io ^ glitch;
    genvar gi;
    for (gi = 0; gi < 4; gi++) begin : g_io
        assign io[gi] = io_oe[gi] ? io_o[gi] : 1'bz;
    end

    xip_qspi #(.IDW(4), .LINE_CRC(LINE_CRC)) dut (
        .clk(clk), .rst_n(rst_n),
        .pclken(bus.pclken), .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite),
        .paddr(bus.paddr), .pwdata(bus.pwdata), .pstrb(bus.pstrb), .pprot(bus.pprot),
        .prdata(bus.prdata), .pready(bus.pready), .pslverr(bus.pslverr),
        .s_axi_awid(awid), .s_axi_awaddr(32'h0), .s_axi_awlen(8'h0), .s_axi_awsize(3'd2),
        .s_axi_awburst(2'b01), .s_axi_awlock(1'b0), .s_axi_awcache(4'h0), .s_axi_awprot(3'h0),
        .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(32'h0), .s_axi_wstrb(4'hF), .s_axi_wlast(wlast), .s_axi_wvalid(wvalid),
        .s_axi_wready(wready), .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid),
        .s_axi_bready(bready),
        .s_axi_arid(arid), .s_axi_araddr(araddr), .s_axi_arlen(arlen), .s_axi_arsize(arsize),
        .s_axi_arburst(arburst), .s_axi_arlock(1'b0), .s_axi_arcache(4'h0), .s_axi_arprot(arprot),
        .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rid(rid), .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rlast(rlast),
        .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .xip_dmode_o(dmode_o), .xip_inv_o(inv_o), .xip_ierr_o(ierr), .cfg_lock_i(cfg_lock), .irq_o(irq),
        .qspi_sck_o(sck), .qspi_cs_n_o(cs_n), .qspi_io_o(io_o), .qspi_io_oe(io_oe), .qspi_io_i(io_in)
    );

    MX66U2G45GXRI54 flash (
        .SCLK(sck), .CS(cs_n), .SI(io[0]), .SO(io[1]), .SIO2(io[2]), .SIO3(io[3]), .RESET(1'b1)
    );

    // ---------------------------------------------------------------- bookkeeping
    int errs = 0, checks = 0;
    byte unsigned ref_mem [int];                // reference flash contents (sparse)
    int  rr_pct = 100;                          // RREADY probability (%)
    int  inv_pulses = 0, dmode_falls = 0;
    logic dmode_d = 0;
    always @(posedge clk) begin
        if (inv_o) inv_pulses++;
        if (dmode_d && !dmode_o) begin
            dmode_falls++;
            if (!inv_o) begin errs++; $display("ERROR %0t: xip_inv_o not set when xip_dmode_o fell", $time); end
        end
        dmode_d <= dmode_o;
    end

    // direct mode must not be entered while an AXI burst is in progress
    int mid_burst_entry = 0;
    logic dm_q = 0;
    always @(posedge clk) begin
        if (rst_n && dut.u_ctrl.dmode && !dm_q && dut.u_axi.act) mid_burst_entry++;
        dm_q <= dut.u_ctrl.dmode;
    end

    // AXI4 protocol checker (shared bus SVA)
    axi4_checker #(.NAME("xip_axi"), .IDW(4)) u_axichk (
        .clk(clk), .rst_n(rst_n),
        .awid(awid), .awaddr(32'h0), .awlen(8'h0), .awsize(3'd2), .awburst(2'b01),
        .awvalid(awvalid), .awready(awready), .wdata(32'h0), .wstrb(4'hF), .wlast(wlast),
        .wvalid(wvalid), .wready(wready), .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst),
        .arvalid(arvalid), .arready(arready), .rid(rid), .rdata(rdata), .rresp(rresp),
        .rlast(rlast), .rvalid(rvalid), .rready(rready));

    `include "xip_qspi_regs_tb.svh"

    localparam [11:0] R_CTRL=12'h000, R_STATUS=12'h004, R_CLK=12'h008, R_XCFG=12'h00C, R_XOFS=12'h010,
                      R_HOLD=12'h014, R_DCTRL=12'h018, R_DCMD=12'h01C, R_DDATA=12'h020, R_DTO=12'h024,
                      R_INTEN=12'h028, R_INTST=12'h02C, R_CCMD=12'h030, R_CPE=12'h034, R_CSEQ=12'h038,
                      R_CCLR=12'h03C, R_CCRCERR=12'h040, R_CCRCRETRY=12'h044, R_CRCEADDR=12'h048;

    function automatic byte unsigned fbyte(int a);
        return ref_mem.exists(a) ? ref_mem[a] : 8'hFF;
    endfunction
    function automatic logic [31:0] fword(int a);   // little-endian word at byte address a (aligned)
        return {fbyte(a+3), fbyte(a+2), fbyte(a+1), fbyte(a)};
    endfunction

    task automatic chk(input bit ok, input string what);
        checks++;
        if (!ok) begin errs++; $display("ERROR %0t: %s", $time, what); end
    endtask

    task automatic wait_clk(int n); repeat (n) @(posedge clk); endtask

    task automatic rd(input [11:0] a, output logic [31:0] d); bus.apb_read(a, d); endtask
    task automatic wr(input [11:0] a, input logic [31:0] d); bus.apb_write(a, d); endtask

    // ---------------------------------------------------------------- AXI read BFM
    task automatic axi_rd(input logic [31:0] a, input logic [7:0] len, input logic [2:0] size,
                          input logic [1:0] burst, input logic [2:0] prot,
                          output logic [31:0] d [$], output logic [1:0] r [$]);
        int n = 0;
        logic [3:0] id = $urandom_range(0, 15);
        d.delete(); r.delete();
        @(posedge clk); #1;
        araddr = a; arlen = len; arsize = size; arburst = burst; arprot = prot; arid = id; arvalid = 1;
        do @(posedge clk); while (!arready);
        #1 arvalid = 0;
        while (n <= len) begin
            rready = ($urandom_range(1, 100) <= rr_pct);
            @(posedge clk);
            if (rvalid && rready) begin
                d.push_back(rdata); r.push_back(rresp);
                chk(rid === id, $sformatf("RID %h != %h", rid, id));
                chk(rlast === (n == len), $sformatf("RLAST=%b at beat %0d/%0d", rlast, n, len));
                n++;
            end
            #1;
        end
        rready = 0;
    endtask

    // AXI4 beat addresses
    function automatic logic [31:0] beat_addr(logic [31:0] a, logic [7:0] len, logic [2:0] size,
                                              logic [1:0] burst, int i);
        logic [31:0] incr = 32'd1 << size;
        logic [31:0] a0 = a & ~(incr - 1);
        logic [31:0] wb = (32'(len) + 1) * incr;
        logic [31:0] lo = a0 & ~(wb - 1);
        if (i == 0) return a;
        if (burst == 2'b00) return a;
        if (burst == 2'b01) return a0 + i * incr;
        return lo + ((a0 - lo + i * incr) % wb);
    endfunction

    // read and compare a burst against the reference (window offset ofs)
    task automatic axi_check(input logic [31:0] a, input logic [7:0] len, input logic [2:0] size,
                             input logic [1:0] burst, input int ofs = 0, input string tag = "");
        logic [31:0] d [$]; logic [1:0] r [$];
        axi_rd(32'h3000_0000 | a, len, size, burst, 3'b000, d, r);
        for (int i = 0; i <= len; i++) begin
            logic [31:0] ba = beat_addr(a, len, size, burst, i);
            logic [31:0] exp = fword(ofs + (ba[23:0] & ~32'd3));
            chk(r[i] == 2'b00 && d[i] === exp,
                $sformatf("%s burst a=%h len=%0d size=%0d burst=%0d beat %0d @%h: got %h/%0d exp %h",
                          tag, a, len, size, burst, i, ba, d[i], r[i], exp));
        end
    endtask

    task automatic axi_wr_reject();
        @(posedge clk); #1 awvalid = 1; awid = 4'h9;
        do @(posedge clk); while (!awready);
        #1 awvalid = 0; wvalid = 1; wlast = 1;
        do @(posedge clk); while (!wready);
        #1 wvalid = 0; wlast = 0; bready = 1;
        do @(posedge clk); while (!bvalid);
        chk(bresp == 2'b10 && bid == 4'h9, $sformatf("write response %0d id %h", bresp, bid));
        #1 bready = 0;
    endtask

    // ---------------------------------------------------------------- direct mode helpers
    task automatic wait_status(input int bitn, input bit val, input int max_cyc = 100000);
        logic [31:0] s; int n = 0;
        do begin rd(R_STATUS, s); n++; end while (s[bitn] !== val && n < max_cyc);
        chk(s[bitn] === val, $sformatf("STATUS[%0d] did not become %0d (STATUS=%h)", bitn, val, s));
    endtask
    task automatic dm_enter();
        wr(R_DCTRL, 1); wait_status(0, 1);
    endtask
    task automatic dm_leave();
        wr(R_DCTRL, 0); wait_status(0, 0);
    endtask
    // one direct transfer: type 0 TX / 1 RX / 2 DUMMY
    task automatic dx(input int typ, input int lanes, input int nbytes, input bit keep,
                      input logic [31:0] txd, output logic [31:0] rxd, input int nclk = 0);
        if (typ == 0) wr(R_DDATA, txd);
        wr(R_DCMD, (nclk << 8) | (keep << 6) | ((nbytes - 1) << 4) | (lanes << 2) | typ);
        wait_status(4, 0);
        rd(R_DDATA, rxd);
    endtask
    task automatic dcmd1(input logic [7:0] op, input bit keep = 0);
        logic [31:0] x; dx(0, 0, 1, keep, op, x);
    endtask
    task automatic daddr4(input logic [31:0] a, input bit keep = 1);
        logic [31:0] x; dx(0, 0, 4, keep, {a[7:0], a[15:8], a[23:16], a[31:24]}, x);
    endtask
    task automatic rdsr(output logic [7:0] sr);
        logic [31:0] x; dcmd1(8'h05, 1); dx(1, 0, 1, 0, 0, x); sr = x[7:0];
    endtask
    task automatic wait_wip(input int max_polls = 200000);
        logic [7:0] sr; int n = 0;
        do begin rdsr(sr); n++; if (n > 4) wait_clk(2000); end while (sr[0] && n < max_polls);
        chk(!sr[0], "flash WIP did not clear");
    endtask

    // ---------------------------------------------------------------- T14 line integrity
    int  ierr_pulses = 0;
    int  cyc = 0;
    always @(posedge clk) cyc++;
    always @(posedge clk) if (ierr) ierr_pulses++;

    localparam int CRC_BASE  = 'h20000;           // flash address of the CRC image (XOFS)
    localparam int CRC_LINES = 256;               // 8 KB of window
    logic [31:0] crc_log [0:CRC_LINES*8-1];       // logical (window) words

    function automatic logic [31:0] crc32c_w(logic [31:0] c, logic [31:0] d);
        logic [31:0] x = c ^ d;
        for (int i = 0; i < 32; i++) x = x[0] ? ((x >> 1) ^ 32'h82F6_3B78) : (x >> 1);
        return x;
    endfunction
    function automatic logic [31:0] line_crc(int line);
        logic [31:0] c = crc32c_w(32'hFFFF_FFFF, line);
        for (int w = 0; w < 8; w++) c = crc32c_w(c, crc_log[line*8 + w]);
        return c ^ 32'hFFFF_FFFF;
    endfunction
    function automatic void put_word(int fa, logic [31:0] v);
        for (int b = 0; b < 4; b++) flash.mxArray[fa + b] = v[8*b +: 8];
    endfunction
    function automatic int rec_addr(int line, int w);   // flash byte address of record word w (8 = CRC)
        return CRC_BASE + line * 36 + w * 4;
    endfunction

    task automatic crc_check(input logic [31:0] a, input logic [7:0] len, input logic [1:0] burst,
                             input string tag, input int bad_line = -1);
        logic [31:0] d [$]; logic [1:0] r [$];
        axi_rd(32'h3000_0000 | a, len, 2, burst, 3'b100, d, r);
        for (int i = 0; i <= len; i++) begin
            logic [31:0] ba = beat_addr(a, len, 2, burst, i);
            int ln = ba[23:5];
            if (ln == bad_line)
                chk(r[i] == 2'b10 && d[i] == 32'h0, $sformatf("%s beat %0d @%h: expected SLVERR, got %h/%0d", tag, i, ba, d[i], r[i]));
            else
                chk(r[i] == 2'b00 && d[i] === crc_log[ba[23:2]],
                    $sformatf("%s beat %0d @%h: got %h/%0d exp %h", tag, i, ba, d[i], r[i], crc_log[ba[23:2]]));
        end
    endtask

    task automatic t14_crc();
        logic [31:0] v, d [$]; logic [1:0] r [$];
        int c0, t0, n0;
        // image: random logical data, 36-byte records with CRC-32C over {line, data}
        for (int l = 0; l < CRC_LINES; l++) begin
            for (int w = 0; w < 8; w++) begin crc_log[l*8 + w] = $urandom; put_word(rec_addr(l, w), crc_log[l*8 + w]); end
            put_word(rec_addr(l, 8), line_crc(l));
        end
        wr(R_XCFG, {8'hA5, 2'b00, 1'b1, 5'd8, 1'b1, 1'b1, 2'd2, 2'd2, 2'd0, 8'hEB});
        wr(R_CLK, 32'h0000_3100);
        wr(R_XOFS, CRC_BASE);
        wr(R_CTRL, 32'h5);                                    // XIP_EN | CRC_EN
        wr(R_CCLR, 1); wr(R_INTST, 32'h1F); wr(R_INTEN, 32'h10);
        wait_status(5, 0);
        rd(R_STATUS, v); chk(v[8] == 1, "STATUS.CRC with LINE_CRC=1 and CRC_EN=1");
        // random bursts (line-aligned INCR8, unaligned INCR, WRAP, single words)
        rr_pct = 70;
        for (int i = 0; i < 120; i++) begin
            int k = $urandom_range(0, 3);
            logic [31:0] a = ($urandom_range(0, CRC_LINES * 32 - 128)) & ~3;
            case (k)
                0: crc_check(a & ~31, 7, 1, "T14 incr8");
                1: crc_check(a, $urandom_range(0, 15), 1, "T14 incr");
                2: crc_check(a, (8'd1 << $urandom_range(1, 3)) - 1, 2, "T14 wrap");
                3: crc_check(a, 0, 1, "T14 single");
            endcase
        end
        rr_pct = 100;
        rd(R_CCRCERR, v); chk(v == 0, $sformatf("T14 CNT_CRCERR=%0d on a clean image", v));
        // sequential line fills: 36-byte records are contiguous, the stream stays open
        wr(R_CCLR, 1); t0 = cyc;
        for (int l = 0; l < 16; l++) crc_check(32'h1000 + l * 32, 7, 1, "T14seq");
        rd(R_CSEQ, v); chk(v >= 15, $sformatf("T14 CNT_SEQ=%0d (records contiguous)", v));
        $display("T14 16 sequential lines with CRC, EBh x4 SCK=clk/2: %0d cycles (%0d per line)", cyc - t0, (cyc - t0) / 16);
        // line buffer: a second word of the same line costs no flash access
        crc_check(32'h500, 0, 1, "T14lb0");
        rd(R_CCMD, n0); rd(R_CPE, c0); n0 += c0; rd(R_CSEQ, c0); n0 += c0;
        t0 = cyc; crc_check(32'h504, 0, 1, "T14lb1");
        rd(R_CCMD, v); rd(R_CPE, c0); v += c0; rd(R_CSEQ, c0); v += c0;
        chk(v == n0, "T14 same-line read served from the line buffer");
        // permanent single-bit error in a data word, then in the CRC word
        begin
            int bl = 37, fa = rec_addr(37, 3);
            flash.mxArray[fa] = flash.mxArray[fa] ^ 8'h10;
            ierr_pulses = 0;
            crc_check(bl * 32, 7, 1, "T14bad", bl);
            crc_check(bl * 32 + 8, 0, 1, "T14badw", bl);
            crc_check((bl + 1) * 32, 7, 1, "T14next");
            rd(R_CCRCERR, v); chk(v == 2, $sformatf("T14 CNT_CRCERR=%0d (expected 2)", v));
            rd(R_CRCEADDR, v); chk(v == bl * 32, $sformatf("T14 CRC_EADDR=%h", v));
            rd(R_INTST, v); chk(v[4], "T14 CRCERR interrupt flag"); chk(irq, "T14 irq_o");
            chk(ierr_pulses == 2, $sformatf("T14 xip_ierr_o pulses=%0d", ierr_pulses));
            flash.mxArray[fa] = flash.mxArray[fa] ^ 8'h10;
            fa = rec_addr(40, 8);
            flash.mxArray[fa + 2] = flash.mxArray[fa + 2] ^ 8'h01;
            crc_check(40 * 32, 7, 1, "T14badcrc", 40);
            flash.mxArray[fa + 2] = flash.mxArray[fa + 2] ^ 8'h01;
            crc_check(40 * 32, 7, 1, "T14fixed");
            wr(R_INTST, 32'h1F);
        end
        // transient error on the pins: first read fails, the re-read passes
        begin
            wr(R_CCLR, 1);
            fork
                crc_check(50 * 32, 7, 1, "T14glitch");
                begin
                    wait (dut.u_axi.fetching && dut.u_axi.f_rcv == 3);
                    @(posedge clk); #0.5 glitch = 4'h5; @(posedge clk); @(posedge clk); #0.5 glitch = 4'h0;
                end
            join
            rd(R_CCRCERR, v); chk(v == 0, $sformatf("T14 transient: CNT_CRCERR=%0d", v));
            rd(R_CCRCRETRY, v); chk(v == 1, $sformatf("T14 transient: CNT_CRCRETRY=%0d", v));
        end
        // address error: window mapped 4 KB off -> every line fails (address in the CRC)
        begin
            wr(R_CCLR, 1);
            wr(R_XOFS, CRC_BASE + 'h1000);
            axi_rd(32'h3000_0000, 7, 2, 1, 3'b100, d, r);
            chk(r[0] == 2'b10 && r[7] == 2'b10, "T14 shifted mapping detected");
            rd(R_CCRCERR, v); chk(v == 1, $sformatf("T14 address error CNT_CRCERR=%0d", v));
            wr(R_XOFS, CRC_BASE);
            wr(R_INTST, 32'h1F);
        end
        // direct mode drops the line buffer
        begin
            crc_check(32'h600, 0, 1, "T14dm0");
            dm_enter(); dm_leave();
            rd(R_CCMD, n0); rd(R_CPE, c0); n0 += c0; rd(R_CSEQ, c0); n0 += c0;
            crc_check(32'h604, 0, 1, "T14dm1");
            rd(R_CCMD, v); rd(R_CPE, c0); v += c0; rd(R_CSEQ, c0); v += c0;
            chk(v == n0 + 1, "T14 line buffer refetched after direct mode");
        end
        wr(R_CTRL, 32'h1); wr(R_XOFS, 0);
        $display("T14 line integrity done errs=%0d", errs);
    endtask

    // ---------------------------------------------------------------- test body
    logic [31:0] v, d [$];
    logic [7:0] sr6;
    logic [1:0]  r [$];
    int t_start, t_cyc;

    initial begin
        bus.init();
        bus.timeout_cycles = 100000;
        rst_n = 0; wait_clk(10); rst_n = 1; wait_clk(5);

        // ---- T0 registers
        xip_qspi_regs_check_all(32'h0);
        $display("T0 registers done err=%0d", bus.err_cnt);

        // flash power-up (vendor example_tb: wait tVSL before the first command)
        #(1_600_000);

        // reference image: random bytes at 0..IMG-1 and IMG2..IMG2+IMG-1 (back door)
        for (int i = 0; i < IMG; i++) begin
            automatic byte unsigned b = $urandom;
            ref_mem[i] = b; flash.mxArray[i] = b;
            b = $urandom; ref_mem[IMG2 + i] = b; flash.mxArray[IMG2 + i] = b;
        end

        // ---- T1 default 03h, single words
        for (int i = 0; i < 40; i++) axi_check($urandom_range(0, IMG - 4) & ~3, 0, 2, 1, 0, "T1");
        rd(R_STATUS, v); chk(v[7] == 0, "PEUNK still set after the first transfer");
        rd(R_CCMD, v); chk(v >= 20, $sformatf("T1 CNT_CMD=%0d", v));
        $display("T1 default READ single words done errs=%0d", errs);

        // ---- T2 random bursts with back-pressure
        rr_pct = 60;
        for (int i = 0; i < 120; i++) begin
            automatic int bt = $urandom_range(0, 2);
            automatic logic [2:0] sz = (i % 5 == 0) ? $urandom_range(0, 2) : 3'd2;
            logic [7:0] ln;
            logic [31:0] a;
            if (bt == 2) begin ln = (8'd1 << $urandom_range(1, 4)) - 1; end
            else ln = $urandom_range(0, 15);
            a = $urandom_range(0, IMG - 1024);
            if (bt == 2 || sz == 2) a = a & ~((32'd1 << sz) - 1);
            axi_check(a, ln, sz, bt, 0, "T2");
        end
        rr_pct = 100;
        $display("T2 random bursts done errs=%0d", errs);

        // ---- T3 sequential line fills (CS held)
        wr(R_CCLR, 1);
        t_start = cyc;
        for (int l = 0; l < 16; l++) axi_check(32'h4000 + l * 32, 7, 2, 1, 0, "T3");
        t_cyc = cyc - t_start;
        rd(R_CCMD, v); chk(v == 1, $sformatf("T3 CNT_CMD=%0d (expected 1)", v));
        rd(R_CSEQ, v); chk(v == 15, $sformatf("T3 CNT_SEQ=%0d (expected 15)", v));
        $display("T3 16 sequential lines, 03h x1 SCK=clk/10 (reset DIV=4): %0d cycles (%0d per line)", t_cyc, t_cyc / 16);

        // ---- T4 direct mode: RDID, QE
        begin
            logic [31:0] id; logic [7:0] sr;
            wr(R_INTEN, 32'hF);
            dm_enter();
            rd(R_INTST, v); chk(v[3], "DENTER interrupt flag");
            chk(irq, "irq_o with DENTER");
            wr(R_INTST, 32'hF);
            chk(dmode_o, "xip_dmode_o in direct mode");
            dcmd1(8'h9F, 1); dx(1, 0, 3, 0, 0, id);
            chk(id[23:0] == {flash.mxArray[flash.oriRDID+2], flash.mxArray[flash.oriRDID+1], flash.mxArray[flash.oriRDID]},
                $sformatf("RDID %h", id[23:0]));
            $display("T4 RDID = %02h %02h %02h", id[7:0], id[15:8], id[23:16]);
            rdsr(sr); $display("T4 SR=%h model SR=%h CR=%h", sr, flash.mxArray[flash.oriSREG], flash.mxArray[flash.oriCREG]);
            dcmd1(8'h06);                                   rdsr(sr); $display("T4 after WREN SR=%h model=%h", sr, flash.mxArray[flash.oriSREG]);  // WREN
            dcmd1(8'h01, 1); begin logic [31:0] x; dx(0, 0, 1, 0, 32'h40, x); end   // WRSR SR=40h
            wait_wip();
            rdsr(sr); chk(sr[6] == 1, $sformatf("QE set (SR=%h)", sr));
            rd(R_INTST, v); chk(v[0], "DDONE interrupt flag");
            wr(R_INTST, 32'hF);
            dm_leave();
            chk(inv_pulses >= 1, "xip_inv_o after leaving direct mode");
            $display("T4 direct mode RDID/WRSR done errs=%0d", errs);
        end

        // ---- T5 4READ EBh 1-4-4 + enhance mode, SCK = clk/2, RXDLY = 1
        wr(R_CLK, 32'h0000_3100);
        wr(R_XCFG, {8'hA5, 2'b00, 1'b1, 5'd8, 1'b1, 1'b1, 2'd2, 2'd2, 2'd0, 8'hEB});
        wr(R_CCLR, 1);
        for (int i = 0; i < 30; i++) axi_check($urandom_range(0, IMG - 4) & ~3, 0, 2, 1, 0, "T5");
        chk(flash.EHMD === 1'b1, "flash in enhance mode after EBh + A5h");
        rd(R_CCMD, v); chk(v == 1, $sformatf("T5 CNT_CMD=%0d (expected 1: later transfers skip the command)", v));
        rd(R_CPE, v);  chk(v >= 25, $sformatf("T5 CNT_PE=%0d", v));
        rr_pct = 70;
        for (int i = 0; i < 80; i++) begin
            automatic int bt = $urandom_range(0, 2);
            automatic logic [7:0] ln = (bt == 2) ? (8'd1 << $urandom_range(1, 4)) - 1 : $urandom_range(0, 15);
            axi_check($urandom_range(0, IMG - 1024) & ~3, ln, 2, bt, 0, "T5");
        end
        rr_pct = 100;
        wr(R_CCLR, 1);
        t_start = cyc;
        for (int l = 0; l < 16; l++) axi_check(32'h8000 + l * 32, 7, 2, 1, 0, "T5seq");
        t_cyc = cyc - t_start;
        rd(R_CSEQ, v); chk(v == 15, $sformatf("T5 CNT_SEQ=%0d (expected 15)", v));
        $display("T5 16 sequential lines, EBh x4 SCK=clk/2: %0d cycles (%0d per line)", t_cyc, t_cyc / 16);
        // single re-addressed line in enhance mode vs first line with command
        wr(R_HOLD, 0);
        t_start = cyc; axi_check(32'hC000, 7, 2, 1, 0, "T5pe"); t_cyc = cyc - t_start;
        $display("T5 one re-addressed line in enhance mode (no command): %0d cycles", t_cyc);
        wr(R_HOLD, 32'hFF);
        $display("T5 quad + enhance mode done errs=%0d", errs);

        // ---- T6 program through direct mode while XIP is in enhance mode
        begin
            automatic logic [31:0] pa = 32'h0000_3000;              // sector 3 (4 KB)
            logic [31:0] x;
            automatic int inv0 = inv_pulses;
            axi_check(pa, 7, 2, 1, 0, "T6pre");            // leaves the stream open in enhance mode
            dm_enter();
            chk(flash.EHMD === 1'b0, "enhance mode left before direct mode");
            dcmd1(8'h06);                                 rdsr(sr6); $display("T6 after WREN SR=%h model=%h", sr6, flash.mxArray[flash.oriSREG]);  // WREN
            dcmd1(8'h20, 1); daddr4(pa, 0);               // SE (4-byte address part)
            $display("T6 after SE SR=%h SCUR=%h cmd=%s phase=%h", flash.mxArray[flash.oriSREG], flash.mxArray[flash.oriSCUR], flash.strCOMD, flash.iPhase);
            wait_wip();
            for (int i = 0; i < 4096; i++) ref_mem[pa + i] = 8'hFF;
            dcmd1(8'h06);
            dcmd1(8'h02, 1); daddr4(pa + 32'h40);         // PP (4-byte address), 32 bytes
            for (int w = 0; w < 8; w++) begin
                automatic logic [31:0] pw = $urandom;
                dx(0, 0, 4, (w != 7), pw, x);
                for (int b = 0; b < 4; b++) ref_mem[pa + 32'h40 + w * 4 + b] = pw[8*b +: 8];
            end
            wait_wip();
            dm_leave();
            chk(inv_pulses > inv0, "xip_inv_o after programming");
            axi_check(pa, 31, 2, 1, 0, "T6post");         // 128 bytes: FF + new page data
            axi_check(pa + 32'h40, 7, 2, 2, 0, "T6wrap");
            chk(flash.EHMD === 1'b1, "enhance mode re-established after direct mode");
            $display("T6 erase/program in direct mode + XIP read-back done errs=%0d", errs);
        end

        // ---- T7 memory-mapped reads during direct mode
        begin
            wr(R_INTST, 32'hF);
            dm_enter();
            axi_rd(32'h3000_0100, 3, 2, 1, 3'b000, d, r);
            chk(r.size() == 4 && r[0] == 2'b10 && r[3] == 2'b10, "data read during direct mode -> SLVERR");
            axi_rd(32'h3000_0100, 7, 2, 1, 3'b100, d, r);
            chk(r[0] == 2'b00 && d[0] == 32'h0 && d[7] == 32'h0, "fetch during direct mode -> OKAY + illegal word");
            wr(R_CTRL, 32'h3);                            // FETCH_ERR = 1
            wait_status(5, 0);
            axi_rd(32'h3000_0100, 0, 2, 1, 3'b100, d, r);
            chk(r[0] == 2'b10, "fetch during direct mode with FETCH_ERR -> SLVERR");
            wr(R_CTRL, 32'h1);
            rd(R_INTST, v); chk(v[2], "DERR interrupt flag");
            dm_leave();
            axi_check(32'h100, 7, 2, 1, 0, "T7post");
            $display("T7 reads during direct mode done errs=%0d", errs);
        end

        // ---- T8 time-out
        begin
            int inv0;
            wr(R_INTST, 32'hF);
            wr(R_DTO, 2);                                 // 2048 idle cycles
            dm_enter();
            inv0 = inv_pulses;
            wait_clk(1800);
            rd(R_STATUS, v); chk(v[0] == 1, "still in direct mode before the time-out (access restarts it)");
            wait_clk(2300);
            chk(dmode_o == 0, "xip_dmode_o low after time-out");
            chk(inv_pulses > inv0, "xip_inv_o on time-out exit");
            rd(R_STATUS, v); chk(v[0] == 0, "STATUS.DMODE cleared by time-out");
            rd(R_DCTRL, v); chk(v[0] == 0, "DCTRL.REQ cleared by time-out");
            rd(R_INTST, v); chk(v[1], "DTO interrupt flag");
            wr(R_DTO, 0); wr(R_INTST, 32'hF);
            axi_check(32'h200, 7, 2, 1, 0, "T8post");
            $display("T8 direct-mode time-out done errs=%0d", errs);
        end

        // ---- T9 configuration change while in enhance mode; XOFS
        begin
            axi_check(32'h300, 7, 2, 1, 0, "T9pre");
            chk(flash.EHMD === 1'b1, "T9 in enhance mode");
            wr(R_XCFG, 32'hA500_4003);                    // back to 03h 1-1-1
            wr(R_CLK, 32'h0000_3001);
            axi_check(32'h300, 7, 2, 1, 0, "T9cfg");
            chk(flash.EHMD === 1'b0, "enhance mode left on configuration change");
            wr(R_XOFS, IMG2);
            for (int i = 0; i < 10; i++) axi_check($urandom_range(0, IMG - 64) & ~3, 7, 2, 1, IMG2, "T9ofs");
            wr(R_XOFS, 0);
            axi_check(32'h40, 3, 2, 1, 0, "T9ofs0");
            $display("T9 configuration change / XOFS done errs=%0d", errs);
        end

        // ---- T10 HOLD = 0, write rejection
        begin
            wr(R_HOLD, 0); wr(R_CCLR, 1);
            for (int l = 0; l < 4; l++) axi_check(32'h5000 + l * 32, 7, 2, 1, 0, "T10");
            rd(R_CSEQ, v); chk(v == 0, $sformatf("T10 CNT_SEQ=%0d with HOLD=0", v));
            rd(R_CCMD, v); chk(v == 4, $sformatf("T10 CNT_CMD=%0d with HOLD=0", v));
            wr(R_HOLD, 32'hFF);
            axi_wr_reject();
            $display("T10 HOLD=0 / write rejection done errs=%0d", errs);
        end

        // ---- T12 other read formats (dummy = 10 clocks at CR.DC=00), SCK = clk/2, RXDLY = 1
        begin
            logic [31:0] fmts [4] = '{
                {8'hFF, 3'b000, 5'd10, 1'b0, 1'b1, 2'd0, 2'd0, 2'd0, 8'h0B},   // FAST READ 1-1-1
                {8'hFF, 3'b000, 5'd10, 1'b0, 1'b1, 2'd1, 2'd0, 2'd0, 8'h3B},   // DREAD     1-1-2
                {8'hFF, 3'b000, 5'd10, 1'b0, 1'b1, 2'd1, 2'd1, 2'd0, 8'hBB},   // 2READ     1-2-2
                {8'hFF, 3'b000, 5'd10, 1'b0, 1'b1, 2'd2, 2'd0, 2'd0, 8'h6B}};  // QREAD     1-1-4
            string nm [4] = '{"0Bh 1-1-1", "3Bh 1-1-2", "BBh 1-2-2", "6Bh 1-1-4"};
            wr(R_CLK, 32'h0000_3100);
            for (int f = 0; f < 4; f++) begin
                wr(R_XCFG, fmts[f]);
                rr_pct = 70;
                for (int i = 0; i < 25; i++) begin
                    automatic int bt = $urandom_range(0, 2);
                    automatic logic [7:0] ln = (bt == 2) ? (8'd1 << $urandom_range(1, 4)) - 1 : $urandom_range(0, 15);
                    axi_check($urandom_range(0, IMG - 1024) & ~3, ln, 2, bt, 0, {"T12 ", nm[f]});
                end
                rr_pct = 100;
                wr(R_CCLR, 1);
                t_start = cyc;
                for (int l = 0; l < 8; l++) axi_check(32'h9000 + l * 32, 7, 2, 1, 0, "T12seq");
                t_cyc = cyc - t_start;
                $display("T12 %s: 8 sequential lines %0d cycles (%0d per line)", nm[f], t_cyc, t_cyc / 8);
            end
            $display("T12 read formats done errs=%0d", errs);
        end

        // ---- T13 direct mode requested in the middle of a long burst (burst completes first)
        begin
            wr(R_XCFG, {8'hA5, 2'b00, 1'b1, 5'd8, 1'b1, 1'b1, 2'd2, 2'd2, 2'd0, 8'hEB});
            fork
                axi_check(32'h6000, 63, 2, 1, 0, "T13burst");
                begin wait_clk(200); wr(R_DCTRL, 1); end
            join
            wait_status(0, 1);
            chk(mid_burst_entry == 0, "direct mode entered while a burst was in progress");
            axi_rd(32'h3000_0000, 0, 2, 1, 3'b000, d, r);
            chk(r[0] == 2'b10, "read after direct mode entered -> SLVERR");
            dm_leave();
            axi_check(32'h6100, 7, 2, 1, 0, "T13post");
            $display("T13 direct mode request during a burst done errs=%0d", errs);
        end

        // ---- T11 controller reset while the flash is in continuous mode (blind exit)
        begin
            axi_check(32'h700, 7, 2, 1, 0, "T11pre");
            chk(flash.EHMD === 1'b1, "T11 flash in enhance mode before the reset");
            wait_clk(5); rst_n = 0; wait_clk(5); rst_n = 1; wait_clk(5);
            rd(R_XCFG, v); chk(v == 32'hA500_4003, "XCFG back to READ 03h after reset");
            for (int i = 0; i < 10; i++) axi_check($urandom_range(0, IMG - 64) & ~3, 7, 2, 1, 0, "T11post");
            chk(flash.EHMD === 1'b0, "flash left enhance mode by the blind exit");
            $display("T11 reset with flash in continuous mode done errs=%0d", errs);
        end

        // ---- T14 line integrity (LINE_CRC=1): CRC records, errors, re-read, address check
        if (LINE_CRC) t14_crc();

        // ---- T15 configuration lock (cfg_lock_i, HSR-XIP-04)
        begin
            logic [31:0] x0, c0, t0;
            rd(R_XCFG, x0); rd(R_CTRL, c0); rd(R_DTO, t0);
            cfg_lock = 1;
            wr(R_XCFG, 32'h0000_000B); wr(R_CTRL, 32'h0); wr(R_DTO, 32'h55); wr(R_DCTRL, 1);
            rd(R_XCFG, v); chk(v == x0, "T15 XCFG write blocked");
            rd(R_CTRL, v); chk(v == c0, "T15 CTRL write blocked");
            rd(R_DTO, v);  chk(v == t0, "T15 DTO write blocked");
            rd(R_DCTRL, v); chk(v == 0, "T15 DCTRL write blocked");
            wait_clk(20);
            rd(R_STATUS, v); chk(v[0] == 0 && v[5] == 0 && v[6] == 0, $sformatf("T15 no direct mode, nothing pending (STATUS=%h)", v));
            axi_check(32'h140, 7, 2, 1, 0, "T15read");
            wr(R_INTST, 32'h1F);                         // status / interrupt registers stay writable
            cfg_lock = 0;
            wr(R_HOLD, 32'h80); rd(R_HOLD, v); chk(v == 32'h80, "T15 writes accepted after unlock");
            wr(R_HOLD, 32'hFF);
            $display("T15 configuration lock done errs=%0d", errs);
        end

        wait_clk(50);
        errs += bus.err_cnt;
        $display("TB checks=%0d apb_checks=%0d dmode_falls=%0d inv_pulses=%0d", checks, bus.chk_cnt, dmode_falls, inv_pulses);
        if (errs == 0) $display("TB_RESULT: PASS");
        else           $display("TB_RESULT: FAIL err=%0d", errs);
        $finish;
    end

    initial begin
        #(400_000_000);
        $display("TB_RESULT: FAIL (global time-out)");
        $finish;
    end

endmodule
