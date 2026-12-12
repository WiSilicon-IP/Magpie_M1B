// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Unit test of soc_mem_fastpath: random fetch / data / AXI-entry traffic against reference
// arrays. Three native-bus masters follow the cpu_m1b_top contract (req and address held until
// ready); the AXI-entry model follows axi4_to_reg (one-cycle en pulse, only when not busy).
//   +define+FP_LAT0   behavioural combinational-read memories (READ_LATENCY = 0)
//   +define+FP_ECC    SEC-DED memories (busy / rhold handshake), with error injection
//   +FETCH_REG via -pvalue+fastpath_tb.FETCH_REG=1
`timescale 1ns/1ps
module fastpath_tb #(parameter FETCH_REG = 0);
`ifdef FP_LAT0
    localparam LAT = 0;
`else
    localparam LAT = 1;
`endif
    localparam RW = 256, SW = 1024;                 // small memories: ROM 1 KB, SRAM 4 KB
    localparam [31:0] RB = 32'h0000_0000, RM = 32'hFFFF_FC00, SB = 32'h2000_0000, SM = 32'hFFFF_F000;
    reg clk = 0, rst_n = 0; always #1 clk = ~clk;
    integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;

    reg         ibus_req = 0, dbus_req = 0;
    reg  [31:0] ibus_addr = 0, dbus_addr = 0, dbus_wdata = 0;
    reg  [3:0]  dbus_wstrb = 0;
    wire        dbus_we = |dbus_wstrb;
    wire        ibus_ready, dbus_ready, s_ibus_req, s_dbus_req;
    wire [31:0] ibus_rdata, dbus_rdata;
    reg         s_ibus_ready = 0, s_dbus_ready = 0;
    reg  [31:0] s_ibus_rdata = 0, s_dbus_rdata = 0;
    reg  [1:0]  x_en = 0;
    reg  [63:0] x_addr = 0, x_wdata = 0;
    reg  [7:0]  x_wstrb = 0;
    wire [63:0] x_rdata, m_addr, m_wdata, m_rdata;
    wire [1:0]  x_err, x_busy, x_rhold, x_rerr, m_en, m_err, m_busy, m_rhold, m_rerr;
    wire [7:0]  m_wstrb;

    logic ibus_err, dbus_err;                 // HSR-CPU-05 error flags (not driven in this test)

    logic s_ibus_err = 1'b0, s_dbus_err = 1'b0;

    soc_mem_fastpath #(.ROM_BASE(RB), .ROM_MASK(RM), .SRAM_BASE(SB), .SRAM_MASK(SM),
                       .READ_LATENCY(LAT), .FETCH_REG(FETCH_REG)) dut (.*);

    // ------------------------------------------------------------------ memories
`ifdef FP_LAT0
    soc_mem #(.WORDS(RW), .READ_ONLY(1), .INIT_HEX("rom.hex")) u_rom (.clk(clk), .en(m_en[0]), .addr(m_addr[31:0]),
        .wstrb(m_wstrb[3:0]), .wdata(m_wdata[31:0]), .rdata(m_rdata[31:0]), .err(m_err[0]));
    soc_mem #(.WORDS(SW), .READ_ONLY(0), .INIT_HEX("ram.hex")) u_sram (.clk(clk), .en(m_en[1]), .addr(m_addr[63:32]),
        .wstrb(m_wstrb[7:4]), .wdata(m_wdata[63:32]), .rdata(m_rdata[63:32]), .err(m_err[1]));
    assign m_busy = 0; assign m_rhold = 0; assign m_rerr = 0;
`elsif FP_ECC
    reg [1:0] inject = 0;
    wire rce, rue, sce, sue; wire [31:0] rea, sea;
    soc_mem_ecc #(.WORDS(RW), .BANK_WORDS(RW), .READ_ONLY(1), .INIT_HEX("rom.hex")) u_rom (.clk(clk), .rst_n(rst_n),
        .en(m_en[0]), .addr(m_addr[31:0]), .wstrb(m_wstrb[3:0]), .wdata(m_wdata[31:0]), .rdata(m_rdata[31:0]),
        .err(m_err[0]), .busy(m_busy[0]), .rhold(m_rhold[0]), .rerr(m_rerr[0]),
        .inject_i(2'b00), .ecc_ce_o(rce), .ecc_ue_o(rue), .ecc_addr_o(rea));
    soc_mem_ecc #(.WORDS(SW), .BANK_WORDS(SW/4), .READ_ONLY(0), .INIT_HEX("ram.hex")) u_sram (.clk(clk), .rst_n(rst_n),
        .en(m_en[1]), .addr(m_addr[63:32]), .wstrb(m_wstrb[7:4]), .wdata(m_wdata[63:32]), .rdata(m_rdata[63:32]),
        .err(m_err[1]), .busy(m_busy[1]), .rhold(m_rhold[1]), .rerr(m_rerr[1]),
        .inject_i(inject), .ecc_ce_o(sce), .ecc_ue_o(sue), .ecc_addr_o(sea));
    integer n_ce = 0; always @(posedge clk) if (sce | rce) n_ce <= n_ce + 1;
    always @(posedge clk) if (rst_n && (sue | rue)) begin $display("FAIL uncorrectable error reported"); $finish; end
`else
    soc_mem_t28 #(.WORDS(RW), .BANK_WORDS(RW), .READ_ONLY(1), .INIT_HEX("rom.hex")) u_rom (.clk(clk), .en(m_en[0]),
        .addr(m_addr[31:0]), .wstrb(m_wstrb[3:0]), .wdata(m_wdata[31:0]), .rdata(m_rdata[31:0]), .err(m_err[0]));
    soc_mem_t28 #(.WORDS(SW), .BANK_WORDS(SW/4), .READ_ONLY(0), .INIT_HEX("ram.hex")) u_sram (.clk(clk), .en(m_en[1]),
        .addr(m_addr[63:32]), .wstrb(m_wstrb[7:4]), .wdata(m_wdata[63:32]), .rdata(m_rdata[63:32]), .err(m_err[1]));
    assign m_busy = 0; assign m_rhold = 0; assign m_rerr = 0;
`endif

    // ----------------------------------------------------------------- reference
    reg [31:0] rom_ref [0:RW-1];
    reg [31:0] ram_ref [0:SW-1];
    initial begin $readmemh("rom.hex", rom_ref); $readmemh("ram.hex", ram_ref); end
    function automatic [31:0] ref_rd(input [31:0] a);
        if ((a & RM) == RB)      ref_rd = rom_ref[a[9:2]];
        else if ((a & SM) == SB) ref_rd = ram_ref[a[11:2]];
        else                     ref_rd = {8'hA5, a[23:0]};          // slow-path marker
    endfunction
    task automatic ref_wr(input [31:0] a, input [3:0] s, input [31:0] d);
        if ((a & SM) == SB) begin
            if (s[0]) ram_ref[a[11:2]][ 7: 0] = d[ 7: 0];
            if (s[1]) ram_ref[a[11:2]][15: 8] = d[15: 8];
            if (s[2]) ram_ref[a[11:2]][23:16] = d[23:16];
            if (s[3]) ram_ref[a[11:2]][31:24] = d[31:24];
        end
    endtask
    function automatic [31:0] rnd_addr(input int kind);   // 0 rom, 1 sram, 2 slow
        case (kind) 0: rnd_addr = RB | ({$urandom} & 32'h3FC);
                    1: rnd_addr = SB | ({$urandom} & 32'hFFC);
              default: rnd_addr = 32'h1000_0000 | ({$urandom} & 32'hFFC); endcase
    endfunction

    integer n_i = 0, n_dr = 0, n_dw = 0, n_x = 0, n_slow = 0, errs = 0;
    integer wi_sum = 0, wi_max = 0, wd_sum = 0, wd_max = 0, iw, dw;
    integer i_rom_solo = 0, i_rom_solo_w = 0;
    integer P_X = 10;          // per-cent chance of an AXI-entry access in an idle cycle
    integer P_D = 60, P_I = 90;
    bit     quiet_x = 0, quiet_d = 0;

    // slow path responder (axil_bridge stand-in): answers after 2..5 cycles
    integer si = 0, sd = 0;
    always @(posedge clk) begin
        s_ibus_ready <= 0; s_dbus_ready <= 0;
        if (s_ibus_req && !s_ibus_ready) begin
            if (si == 0) si <= 2 + ($urandom % 4);
            else begin si <= si - 1; if (si == 1) begin s_ibus_ready <= 1; s_ibus_rdata <= ref_rd(ibus_addr); end end
        end
        if (s_dbus_req && !s_dbus_ready) begin
            if (sd == 0) sd <= 2 + ($urandom % 4);
            else begin sd <= sd - 1; if (sd == 1) begin s_dbus_ready <= 1; s_dbus_rdata <= ref_rd(dbus_addr); end end
        end
    end

    // fetch master
    initial begin
        @(posedge rst_n);
        forever begin
            @(negedge clk);
            if (($urandom % 100) < P_I) begin
                int kind; kind = ($urandom % 10 < 7) ? 0 : ($urandom % 10 < 8) ? 1 : 2;
                ibus_addr = rnd_addr(kind); ibus_req = 1; iw = 0;
                forever begin
                    @(posedge clk);
                    if (ibus_ready) begin
                        if (ibus_rdata !== ref_rd(ibus_addr)) begin errs++; $display("FAIL fetch %h got %h exp %h @%0d", ibus_addr, ibus_rdata, ref_rd(ibus_addr), cyc); end
                        break;
                    end
                    iw++;
                end
                n_i++; if (kind == 2) n_slow++; else begin wi_sum += iw; if (iw > wi_max) wi_max = iw; end
                if (kind == 0 && quiet_x && quiet_d) begin i_rom_solo++; i_rom_solo_w += iw; end
                @(negedge clk); ibus_req = 0;
            end
        end
    end
    // data master
    initial begin
        @(posedge rst_n);
        forever begin
            @(negedge clk);
            if (!quiet_d && ($urandom % 100) < P_D) begin
                int kind; bit wr; reg [31:0] exp;
                kind = ($urandom % 10 < 6) ? 1 : ($urandom % 10 < 5) ? 0 : 2;
                wr = (kind != 2) && ($urandom % 3 == 0);
                dbus_addr = rnd_addr(kind); dbus_wdata = $urandom;
                dbus_wstrb = wr ? (($urandom % 2) ? 4'hf : (4'h1 << ($urandom % 4))) : 4'h0;
                if (wr && kind == 0) dbus_wstrb = 4'h0;              // ROM writes go to the slow path: not modelled here
                dbus_req = 1; dw = 0;
                forever begin
                    @(posedge clk);
                    if (dbus_ready) begin
                        if (dbus_wstrb == 0) begin
                            if (dbus_rdata !== ref_rd(dbus_addr)) begin errs++; $display("FAIL dread %h got %h exp %h @%0d", dbus_addr, dbus_rdata, ref_rd(dbus_addr), cyc); end
                            n_dr++;
                        end else begin ref_wr(dbus_addr, dbus_wstrb, dbus_wdata); n_dw++; end
                        break;
                    end
                    dw++;
                end
                if (kind != 2) begin wd_sum += dw; if (dw > wd_max) wd_max = dw; end
                @(negedge clk); dbus_req = 0; dbus_wstrb = 0;
            end
        end
    end
    // AXI-entry master (axi4_to_reg contract)
    initial begin
        @(posedge rst_n);
        forever begin
            @(negedge clk);
            if (!quiet_x && ($urandom % 100) < P_X) begin
                int k; bit wr; reg [31:0] a, d, exp; reg [3:0] s;
                k = $urandom % 2; wr = (k == 1) && ($urandom % 2);
                a = rnd_addr(k); d = $urandom; s = wr ? 4'hf : 4'h0;
                while (x_busy[k]) @(negedge clk);
                x_addr[k*32 +: 32] = a; x_wdata[k*32 +: 32] = d; x_wstrb[k*4 +: 4] = s; x_en[k] = 1;
                if (LAT == 0 && !wr) begin #0.5; if (x_rdata[k*32 +: 32] !== ref_rd(a)) begin errs++; $display("FAIL xread0 %h @%0d", a, cyc); end end
                @(posedge clk); if (wr) ref_wr(a, s, d);
                @(negedge clk); x_en[k] = 0; x_wstrb[k*4 +: 4] = 0;
                if (LAT != 0 && !wr) begin
                    while (x_rhold[k]) @(negedge clk);
                    if (x_rdata[k*32 +: 32] !== ref_rd(a)) begin errs++; $display("FAIL xread %h got %h exp %h @%0d", a, x_rdata[k*32 +: 32], ref_rd(a), cyc); end
                end
                n_x++;
                @(negedge clk); @(negedge clk);                       // a2r: at most one access in three cycles
            end
        end
    end
`ifdef FP_ECC
    // inject single-bit errors into some SRAM writes: every later read must still be correct
    always @(negedge clk) inject <= (($urandom % 8) == 0) ? 2'b01 : 2'b00;
`endif

    initial begin
        repeat (5) @(posedge clk); rst_n = 1;
        repeat (60000) @(posedge clk);
        quiet_x = 1; quiet_d = 1; repeat (8) @(posedge clk);          // uncontended fetch: exact wait count
        i_rom_solo = 0; i_rom_solo_w = 0; repeat (4000) @(posedge clk);
        $display("STATS fetch=%0d dread=%0d dwrite=%0d xacc=%0d slow=%0d  fast fetch wait avg=%0.2f max=%0d  fast data wait avg=%0.2f max=%0d  solo ROM fetch wait=%0.3f",
                 n_i, n_dr, n_dw, n_x, n_slow, 1.0*wi_sum/(n_i-n_slow), wi_max, 1.0*wd_sum/(n_dr+n_dw), wd_max, 1.0*i_rom_solo_w/i_rom_solo);
`ifdef FP_ECC
        $display("STATS corrected=%0d", n_ce);
        if (n_ce < 50) begin errs++; $display("FAIL too few corrected errors"); end
`endif
        if (LAT == 1 && i_rom_solo_w != i_rom_solo * (FETCH_REG ? 2 : 1)) begin errs++; $display("FAIL uncontended ROM fetch wait states"); end
        if (LAT == 0 && i_rom_solo_w != (FETCH_REG ? i_rom_solo : 0))    begin errs++; $display("FAIL uncontended ROM fetch wait states (lat0)"); end
        if (n_i < 5000 || n_dr < 3000 || n_dw < 1000 || n_x < 1000) begin errs++; $display("FAIL too little traffic"); end
        if (errs == 0) $display("PASS fastpath_tb LAT=%0d FETCH_REG=%0d", LAT, FETCH_REG); else $display("FAIL fastpath_tb errors=%0d", errs);
        $finish;
    end
endmodule
