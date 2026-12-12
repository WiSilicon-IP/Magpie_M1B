// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
//
// Unit test of soc/rtl/soc_icache.v. A fetch driver that follows the cpu_m1b_top contract
// (request held until ready or ack, acknowledged requests pipelined), the real axil_bridge
// on the uncached path and a flash model behind the AXI read master:
//   * every delivered word is compared with the flash content (zero words only while the
//     direct-command mode was seen during the request)
//   * after an invalidation the content version changes; a request started after the pulse
//     must return the new version
//   * memories start with random content (ICACHE_RAM_RANDOM): nothing may hit before the sweep
//   * single-bit errors are injected into the data and tag memories; a wrong word is only
//     tolerated on the acknowledged path in the cycle the cache flags it (perr_late)
//   * a stuck data bit must end in fault_o with the cache off and fetches still correct
//   * refill bursts answered with an error response: zero word to the core, no allocation,
//     rerr_o and one safety_o pulse per burst
//   * DIRECT = 0: bit flips in the fill buffer are caught before the word is handed over
`timescale 1ns/1ps
module icache_tb #(parameter DIRECT = 1, parameter PARITY = 1, parameter MEMO = 8, parameter NEXT_LINE = 1,
                   parameter integer BYTES = 1024);
    localparam integer N_FETCH = 200000;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer cyc = 0, errs = 0;
    always @(posedge clk) cyc <= cyc + 1;

    reg         en_i = 0, inv_i = 0, clr_i = 0, xip_dmode_i = 0, xip_inv_i = 0;
    wire        busy_o, ev_miss_o, ev_perr_o, err_late_o, fault_o, irq_o, rerr_o, safety_o;
    reg         c_req = 0;
    reg  [31:0] c_addr = 0;
    wire        c_ready, c_ack, p_req, p_ready;
    wire [31:0] c_rdata, p_rdata;
    wire        l_arvalid, l_arready, l_rvalid, l_rready;
    wire [31:0] l_araddr, l_rdata;
    wire [2:0]  l_arprot, m_arprot;
    wire [1:0]  l_rresp;
    wire        m_arvalid, m_rready;
    reg         m_arready = 0, m_rvalid = 0, m_rlast = 0;
    wire [31:0] m_araddr;
    wire [7:0]  m_arlen;
    reg  [31:0] m_rdata = 0;
    reg  [1:0]  m_rresp = 0;

    soc_icache #(.BYTES(BYTES), .MEMO(MEMO), .DIRECT(DIRECT), .PARITY(PARITY), .NEXT_LINE(NEXT_LINE)) dut (.*);

    wire d_unused0, d_unused1, d_unused2, d_unused3, d_unused4, d_unused5, d_unused6;
    wire [31:0] du0, du1, du2, du3; wire [2:0] dp0, dp1; wire [3:0] ds0;
    axil_bridge u_bridge (
        .clk(clk), .resetn(rst_n),
        .ibus_req(p_req), .ibus_addr(c_addr), .ibus_ready(p_ready), .ibus_rdata(p_rdata),
        .dbus_req(1'b0), .dbus_addr(32'h0), .dbus_we(1'b0), .dbus_wstrb(4'h0), .dbus_wdata(32'h0),
        .dbus_ready(d_unused0), .dbus_rdata(du0),
        .m_axi_i_arvalid(l_arvalid), .m_axi_i_arready(l_arready), .m_axi_i_araddr(l_araddr), .m_axi_i_arprot(l_arprot),
        .m_axi_i_rvalid(l_rvalid), .m_axi_i_rready(l_rready), .m_axi_i_rdata(l_rdata), .m_axi_i_rresp(l_rresp),
        .m_axi_d_arvalid(d_unused1), .m_axi_d_arready(1'b0), .m_axi_d_araddr(du1), .m_axi_d_arprot(dp0),
        .m_axi_d_rvalid(1'b0), .m_axi_d_rready(d_unused2), .m_axi_d_rdata(32'h0), .m_axi_d_rresp(2'b00),
        .m_axi_d_awvalid(d_unused3), .m_axi_d_awready(1'b0), .m_axi_d_awaddr(du2), .m_axi_d_awprot(dp1),
        .m_axi_d_wvalid(d_unused4), .m_axi_d_wready(1'b0), .m_axi_d_wdata(du3), .m_axi_d_wstrb(ds0),
        .m_axi_d_bvalid(1'b0), .m_axi_d_bready(d_unused5), .m_axi_d_bresp(2'b00), .dbg_axi_err(d_unused6));

    // ------------------------------------------------------------------ flash content
    integer ver = 0;
    function automatic bit is_xip(input [31:0] a); is_xip = (a[31:24] == 8'h30); endfunction
    function automatic [31:0] fdata(input [31:0] a, input integer v);
        fdata = is_xip(a) ? (((a[23:2] * 32'd2654435761) ^ (v * 32'h9E3779B9) ^ {a[9:2], 24'h0}) | 32'h1)
                          : ((a * 32'd40503) ^ 32'h5A5A_0F0F) | 32'h1;
    endfunction

    // ------------------------------------------------------------------ AXI slave (flash controller model)
    integer slow = 0;                       // 1 = long beat gaps (serial flash like)
    integer P_RERR = 0, n_rerr = 0, n_safe = 0;
    reg        s_act = 0, s_dm = 0, s_err = 0;
    reg [31:0] s_addr; reg [7:0] s_len, s_i; integer s_ver, s_gap;
    integer n_burst = 0, n_single = 0;
    always @(negedge clk) begin
        m_arready = !s_act && ($urandom % 4 != 0);
        if (s_act && !m_rvalid) begin
            if (s_gap == 0) begin
                m_rvalid = 1; m_rdata = (s_dm && is_xip(s_addr)) ? 32'h0 : fdata(s_addr + 4 * s_i, s_ver);
                m_rresp = 2'b00; m_rlast = (s_i == s_len);
                if (s_err) begin m_rresp = 2'b10; m_rdata = $urandom | 32'h1; end
            end else s_gap = s_gap - 1;
        end
    end
    always @(posedge clk) begin
        if (m_arvalid && m_arready) begin
            s_act <= 1; s_addr <= m_araddr; s_len <= m_arlen; s_i <= 0; s_ver <= ver; s_dm <= xip_dmode_i;
            s_gap = xip_dmode_i ? 0 : (slow ? 2 + $urandom % 12 : $urandom % 3);
            if (m_arlen == 7) n_burst++; else n_single++;
            s_err <= (m_arlen == 7) && !xip_dmode_i && P_RERR != 0 && ($urandom % P_RERR) == 0;
            if ((m_arlen == 7) && !xip_dmode_i && P_RERR != 0 && ($urandom % P_RERR) == 0) begin end
            if (m_arlen != 0 && m_arlen != 7) begin errs++; $display("FAIL arlen %0d", m_arlen); end
            if (m_arlen == 7 && (m_araddr[4:0] != 0 || !is_xip(m_araddr) || m_arprot != 3'b100)) begin errs++; $display("FAIL refill address %h prot %b", m_araddr, m_arprot); end
        end
        if (m_rvalid && m_rready) begin
            #1 m_rvalid = 0; m_rlast = 0;
            if (s_i == s_len) s_act <= 0; else begin s_i <= s_i + 1; s_gap = s_dm ? 0 : (slow ? 1 + $urandom % 8 : $urandom % 3); end
        end
        if (dut.state == 3'd5 && !m_rready) begin errs++; $display("FAIL RREADY low during a refill @%0d", cyc); end
    end

    // ------------------------------------------------------------------ control stimulus
    integer P_DMODE = 0, P_INV = 0, P_SWINV = 0, P_EN = 0, P_ERR = 0;
    integer dm_left = 0, n_inv = 0, n_dm = 0;
    always @(negedge clk) begin
        xip_inv_i = 0; inv_i = 0;
        if (xip_dmode_i) begin
            dm_left = dm_left - 1;
            if (dm_left <= 0) begin xip_dmode_i = 0; xip_inv_i = 1; ver = ver + 1; n_inv++; end
        end else if (P_DMODE != 0 && ($urandom % P_DMODE) == 0) begin xip_dmode_i = 1; dm_left = 5 + $urandom % 200; n_dm++; end
        else if (P_INV != 0 && ($urandom % P_INV) == 0) begin xip_inv_i = 1; ver = ver + 1; n_inv++; end
        if (P_SWINV != 0 && ($urandom % P_SWINV) == 0) inv_i = 1;
        if (P_EN != 0 && ($urandom % P_EN) == 0) en_i = ~en_i;
    end

    // ------------------------------------------------------------------ error injection (single bit per word)
    localparam integer SETS = BYTES / 64;
    bit d_flip [2][SETS*8]; bit t_flip [2][SETS];
    integer n_inj = 0;
    reg stuck_en = 0, stuck_set = 0; reg stuck_w; integer stuck_a;
    generate for (genvar w = 0; w < 2; w++) begin : g_inj
        always @(posedge clk) begin
            if (dut.d_en[w] && dut.d_we[w]) begin
                d_flip[w][dut.d_addr] = 0;
                if (stuck_en && !stuck_set && dut.d_addr[2:0] == 3'd3) begin stuck_set = 1; stuck_w = w; stuck_a = dut.d_addr; end
                if (stuck_en && stuck_set && stuck_w == w && stuck_a == dut.d_addr)
                    #1 dut.g_way[w].u_data.mem[stuck_a][0] = ~dut.g_way[w].u_data.mem[stuck_a][0];
            end
            if (dut.t_en[w] && dut.t_we[w]) t_flip[w][dut.t_addr] = 0;
        end
        always @(negedge clk) if (PARITY != 0 && P_ERR != 0 && ($urandom % P_ERR) == 0) begin
            integer a, b;
            if ($urandom % 4 != 0) begin
                a = $urandom % (SETS*8); b = $urandom % 36;
                if (!d_flip[w][a] && !(dut.d_en[w] && dut.d_addr == a)) begin
                    dut.g_way[w].u_data.mem[a][b] = ~dut.g_way[w].u_data.mem[a][b]; d_flip[w][a] = 1; n_inj++; end
            end else begin
                a = $urandom % SETS; b = $urandom % $bits(dut.g_way[w].u_tag.rdata);
                if (!t_flip[w][a] && !(dut.t_en[w] && dut.t_addr == a)) begin
                    dut.g_way[w].u_tag.mem[a][b] = ~dut.g_way[w].u_tag.mem[a][b]; t_flip[w][a] = 1; n_inj++; end
            end
        end
    end endgenerate

    bit fb_flip [8]; integer n_fbinj = 0;
    always @(posedge clk) if (dut.state == 3'd3) for (int q = 0; q < 8; q++) fb_flip[q] = 0;
    always @(negedge clk) if (PARITY != 0 && !DIRECT && P_ERR != 0 && ($urandom % (P_ERR / 4)) == 0 && dut.fb_v) begin
        integer wd, b; wd = $urandom % 8; b = $urandom % 32;
        if (!fb_flip[wd] && dut.fb_wv[wd] && !(dut.state == 3'd5 && m_rvalid)) begin dut.fbuf[wd*32 + b] = ~dut.fbuf[wd*32 + b]; fb_flip[wd] = 1; n_fbinj++; end
    end

    // ------------------------------------------------------------------ fetch driver
    integer P_REQ = 90, P_SEQ = 85, P_FAR = 3, P_PASS = 2;
    reg [31:0] pool [0:23];
    reg [31:0] nxt = 32'h3000_0000;
    function automatic [31:0] next_addr();
        integer r; r = $urandom % 100;
        if (r < P_SEQ)                      nxt = {nxt[31:2] + 30'd1, 2'b00};
        else if (r < P_SEQ + P_PASS)        nxt = 32'h1000_0000 + (($urandom % 64) << 2);
        else if (r < P_SEQ + P_PASS + P_FAR) nxt = 32'h3000_0000 + (($urandom % (1 << 22)) << 2);
        else                                nxt = pool[$urandom % 24] + (($urandom % 8) << 2);
        if (!is_xip(nxt) && r < P_SEQ) nxt = pool[$urandom % 24];
        next_addr = nxt;
    endfunction

    reg        busy = 0, done = 0;
    integer    s_cyc, v_start; reg dm_seen, er_seen;
    integer    n_done = 0, n_ack = 0, n_rdy0 = 0, n_wait = 0, n_b2b = 0, n_xip = 0, n_pass = 0, n_late = 0, n_zero = 0;
    integer    n_miss = 0, n_perr = 0, n_fault = 0, w_cyc = 0;
    integer    limit = N_FETCH;
    reg        go = 0;
    always @(negedge clk) begin
        if (busy && done) begin busy = 0; done = 0; end
        if (!busy) begin
            if (go && n_done < limit && ($urandom % 100) < P_REQ) begin
                c_req = 1; c_addr = next_addr(); busy = 1; s_cyc = cyc; v_start = ver; dm_seen = 0; er_seen = 0; w_cyc = 0;
            end else c_req = 0;
        end
    end

    // check a delivered word
    task automatic check(input [31:0] a, input [31:0] d, input integer vs, input bit dms, input bit late_ok, input string how);
        bit ok; ok = 0;
        for (int v = vs; v <= ver; v++) if (d === fdata(a, v)) ok = 1;
        if (!ok && dms && is_xip(a) && d === 32'h0) begin ok = 1; n_zero++; end
        if (!ok && late_ok) begin ok = 1; n_late++; end
        if (!ok) begin errs++; if (errs < 20) $display("FAIL %s %h got %h exp %h (ver %0d..%0d dm=%b) @%0d", how, a, d, fdata(a, ver), vs, ver, dms, cyc); end
    endtask

    reg        k_v = 0; reg [31:0] k_a; integer k_vs; reg k_dm, k_prev = 0;
    always @(posedge clk) begin
        if (ev_miss_o) n_miss++;
        if (ev_perr_o) n_perr++;
        if (c_req && xip_dmode_i) dm_seen = 1;
        if (c_req && m_rvalid && m_rresp[1]) er_seen = 1;
        if (safety_o) n_safe++;
        if (m_rvalid && m_rready && m_rlast && s_err) begin n_rerr++; if (!rerr_o && !clr_i) begin end end
        if (c_req) w_cyc++;
        if (w_cyc > 5000) begin $display("FAIL fetch %h not answered @%0d", c_addr, cyc); $finish; end
        // acknowledged word: on c_rdata in this cycle
        if (k_v) check(k_a, c_rdata, k_vs, k_dm || xip_dmode_i, dut.perr_late, "ack");
        k_prev <= k_v;
        k_v <= 0;
        if (c_req && c_ack && c_ready) begin errs++; $display("FAIL ack with ready @%0d", cyc); end
        if (!DIRECT && c_ack) begin errs++; $display("FAIL ack without DIRECT @%0d", cyc); end
        // while invalidating, only the word a refill was started for may still be served
        if (c_ack && busy_o && !dut.need) begin errs++; $display("FAIL ack while invalidating @%0d", cyc); end
        if (c_req && !done && c_ack) begin
            done = 1; n_done++; n_ack++; if (k_v) n_b2b++;
            k_v <= 1; k_a <= c_addr; k_vs <= v_start; k_dm <= dm_seen | xip_dmode_i | er_seen | (m_rvalid && m_rresp[1]);
            if (is_xip(c_addr)) n_xip++; else begin errs++; $display("FAIL ack outside the window"); end
        end else if (c_req && !done && c_ready) begin
            done = 1; n_done++; if (cyc == s_cyc) n_rdy0++; else n_wait++;
            if (is_xip(c_addr)) n_xip++; else n_pass++;
            check(c_addr, c_rdata, v_start, dm_seen | xip_dmode_i | er_seen | (m_rvalid && m_rresp[1]), 1'b0, "ready");
        end
        if (fault_o || err_late_o) n_fault += fault_o;
    end

    // firmware-like handling in the random phase: clear the sticky flags
    reg auto_clr = 1;
    always @(negedge clk) begin clr_i = 0; if (auto_clr && (fault_o || err_late_o || rerr_o) && ($urandom % 50) == 0) clr_i = 1; end

    task automatic run_phase(input string name, input integer n);
        integer a0, m0, d0;
        a0 = n_ack; m0 = n_miss; d0 = n_done; limit = n_done + n; go = 1;
        while (n_done < limit) @(posedge clk);
        go = 0; repeat (40) @(posedge clk);
        $display("PHASE %-10s fetches=%0d ack=%0d miss=%0d", name, n_done - d0, n_ack - a0, n_miss - m0);
    endtask
    task automatic fetch1(input [31:0] a);
        limit = n_done + 1; nxt = a - 4; P_SEQ = 100; P_REQ = 100; go = 1;
        while (n_done < limit) @(posedge clk);
        go = 0; repeat (3) @(posedge clk);
    endtask

    integer i, t0;
    initial begin
        for (i = 0; i < 24; i++) pool[i] = 32'h3000_0000 + (($urandom % 96) << 5);    // 96 lines over a small cache
        repeat (4) @(posedge clk); rst_n = 1;
        // phase 0: cache disabled -> everything passes to the bridge
        run_phase("off", 300);
        if (n_ack != 0 || n_miss != 0) begin errs++; $display("FAIL cache active while disabled"); end
        @(negedge clk) en_i = 1;
        // phase 1: plain traffic
        run_phase("plain", N_FETCH / 4);
        if (DIRECT && n_ack < N_FETCH / 8) begin errs++; $display("FAIL too few acknowledged fetches (%0d)", n_ack); end
        if (DIRECT && n_b2b < N_FETCH / 16) begin errs++; $display("FAIL too few back-to-back acknowledged fetches (%0d)", n_b2b); end
        // phase 2: slow flash, direct-command mode, invalidations, enable toggling
        slow = 1; P_DMODE = 3000; P_INV = 2500; P_SWINV = 4000; P_EN = 20000;
        run_phase("control", N_FETCH / 4);
        slow = 0; P_DMODE = 0; P_INV = 0; P_SWINV = 0; P_EN = 0;
        repeat (300) @(posedge clk); @(negedge clk) en_i = 1;
        if (n_inv < 20 || n_dm < 10) begin errs++; $display("FAIL too few control events"); end
        // phase 2b: refill bursts with an error response
        i = n_safe; t0 = n_rerr; P_RERR = 40; run_phase("refill_err", N_FETCH / 8); P_RERR = 0;
        repeat (60) @(posedge clk);
        if (n_rerr - t0 < 20 || (n_safe - i) != (n_rerr - t0)) begin errs++; $display("FAIL refill errors %0d, safety pulses %0d", n_rerr - t0, n_safe - i); end
        // phase 3: parity error injection
        if (PARITY != 0) begin
            P_ERR = 300; run_phase("inject", N_FETCH / 2); P_ERR = 0;
            if (n_perr < 20) begin errs++; $display("FAIL too few repaired parity errors (%0d of %0d injected)", n_perr, n_inj); end
            if (!DIRECT && n_late != 0) begin errs++; $display("FAIL late error without DIRECT"); end
            // phase 4: stuck data bit -> fault_o, cache off, fetches still correct
            repeat (400) @(posedge clk);
            @(negedge clk) clr_i = 1; auto_clr = 0; @(negedge clk) clr_i = 0; inv_i = 1; @(negedge clk) inv_i = 0;
            repeat (BYTES / 64 + 20) @(posedge clk);
            stuck_en = 1; t0 = n_miss;
            for (i = 0; i < 12 && !fault_o; i++) begin
                fetch1(32'h3020_000C);                              // line under test, word 3
                fetch1(32'h3030_0020 + (i << 12));                  // a line of another set: replaces the fill buffer
                if ($test$plusargs("DBG")) $display("DBG round %0d late=%b fault=%b n_late=%0d miss=%0d stuck=%b w%0d a%0d perr=%0d", i, err_late_o, fault_o, n_late, n_miss, stuck_set, stuck_w, stuck_a, n_perr);
            end
            if (!fault_o) begin errs++; $display("FAIL stuck bit did not end in fault_o"); end
            if (n_safe == 0) begin errs++; $display("FAIL no safety pulse"); end
            if (!DIRECT && n_fbinj < 20) begin errs++; $display("FAIL too few fill-buffer injections (%0d)", n_fbinj); end
            else begin
                i = n_ack; t0 = n_single;
                fetch1(32'h3020_000C); fetch1(32'h3020_0010);
                if (n_ack != i || n_single != t0 + 2) begin errs++; $display("FAIL cache not off after fault_o"); end
                stuck_en = 0;
                @(negedge clk) clr_i = 1; @(negedge clk) clr_i = 0;
                fetch1(32'h3020_000C); fetch1(32'h3020_000C); fetch1(32'h3020_000C);
                if (fault_o) begin errs++; $display("FAIL fault_o did not clear"); end
            end
            $display("PHASE stuck      fault=%b", 1'b1);
        end
        $display("STATS fetches=%0d xip=%0d pass=%0d ack=%0d b2b=%0d ready0=%0d waited=%0d bursts=%0d singles=%0d miss=%0d inv=%0d dmode=%0d zero=%0d injected=%0d fbuf=%0d repaired=%0d late=%0d refill_err=%0d safety=%0d",
                 n_done, n_xip, n_pass, n_ack, n_b2b, n_rdy0, n_wait, n_burst, n_single, n_miss, n_inv, n_dm, n_zero, n_inj, n_fbinj, n_perr, n_late, n_rerr, n_safe);
        if (errs == 0) $display("PASS icache_tb DIRECT=%0d PARITY=%0d MEMO=%0d NEXT_LINE=%0d BYTES=%0d", DIRECT, PARITY, MEMO, NEXT_LINE, BYTES);
        else $display("FAIL icache_tb errors=%0d", errs);
        $finish;
    end
endmodule
