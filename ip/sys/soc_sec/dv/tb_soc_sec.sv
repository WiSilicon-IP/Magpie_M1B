// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_soc_sec -- unit test for soc_sec (lifecycle, debug authentication, SHA-256,
// boot record). Test ids in the log: SEC-Tn.
//   T1 generated register test (reset, decode, RW)
//   T2 lifecycle decode, debug gating, lc_prod, bad-code violation pulse  HSR: HSR-DBG-01
//   T3 software SHA-256 through APB, double-buffered (hashlib vectors)
//   T4 PROD: authdata ignored, never authenticated, SBA off             HSR: HSR-DBG-01
//   T5 RMA: wrong token -> fail + wait, right token -> unlocked           HSR: HSR-DBG-02
//   T6 authentication during a software hash: both results correct
//   T7 lock-out after AUTH_MAX_FAILS, sec_viol pulse, POR clears          HSR: HSR-DBG-02
//   T8 KEY_LOCK hides OTP values; BOOT_STAT survives system reset; BOOT_LOCK
//   T9 interrupt (IS & IE)
`timescale 1ns/1ps
module tb_soc_sec;
    reg clk = 0, por_n = 0, sys_n = 0;
    always #1 clk = ~clk;
    apb_if #(.AW(12)) bus (.pclk(clk), .presetn(sys_n));

    reg  [7:0]   lc = 8'h5A;
    reg          otp_valid = 0;
    reg  [255:0] rot_hash = {8{32'hC0DE_0000}} ^ {32'd0, 32'd1, 32'd2, 32'd3, 32'd4, 32'd5, 32'd6, 32'd7};
    localparam [255:0] TOKEN = 256'h000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f;
    localparam [255:0] UNLOCK_HASH = 256'h630dcd2966c4336691125448bbb25b4ff412a49c732db2c8abc1b8581bd710dd;
    reg  [31:0]  min_ver = 32'h0000_0007;
    reg          ad_we = 0;
    reg  [31:0]  ad_wd = 0;
    wire [31:0]  ad_rd;
    wire         authed, authbusy, sba_en, lc_prod, viol, irq;

    soc_sec #(.AUTH_DLY_LOG2(4), .AUTH_MAX_FAILS(8)) dut (
        .clk(clk), .por_rst_n(por_n), .sys_rst_n(sys_n),
        .psel(bus.psel), .penable(bus.penable), .pwrite(bus.pwrite), .paddr(bus.paddr),
        .pwdata(bus.pwdata), .pstrb(bus.pstrb), .prdata(bus.prdata), .pready(bus.pready),
        .pslverr(bus.pslverr),
        .lc_state_i(lc), .otp_valid_i(otp_valid), .otp_rot_key_hash_i(rot_hash),
        .otp_dbg_unlock_hash_i(UNLOCK_HASH), .otp_min_version_i(min_ver),
        .dbg_authenticated_o(authed), .dbg_authbusy_o(authbusy), .dbg_sba_en_o(sba_en),
        .dbg_authdata_we_i(ad_we), .dbg_authdata_wdata_i(ad_wd), .dbg_authdata_rdata_o(ad_rd),
        .lc_prod_o(lc_prod), .sec_viol_o(viol), .irq_o(irq)
    );

    `include "soc_sec_regs_tb.svh"

    localparam A_STATUS = 12'h000, A_CTRL = 12'h004, A_BSTAT = 12'h008, A_BREC = 12'h00C,
               A_MINV = 12'h010, A_IS = 12'h014, A_IE = 12'h018, A_ROT = 12'h020,
               A_SCTRL = 12'h040, A_MSG = 12'h080, A_DIG = 12'h0C0;

    integer viol_cnt = 0;
    always @(posedge clk) if (viol) viol_cnt <= viol_cnt + 1;

    task automatic check(input bit cond, input string what);
        bus.chk_cnt++;
        if (!cond) begin bus.err_cnt++; $display("[%0t] CHECK FAIL %s", $time, what); end
    endtask

    task automatic por();
        por_n = 0; sys_n = 0;
        repeat (3) @(posedge clk);
        #0.2 por_n = 1; sys_n = 1;
        repeat (2) @(posedge clk);
    endtask

    task automatic sys_reset();
        @(posedge clk); #0.2 sys_n = 0;
        repeat (3) @(posedge clk); #0.2 sys_n = 1;
        repeat (2) @(posedge clk);
    endtask

    task automatic authdata_write(input [31:0] d);
        @(posedge clk); #0.2 ad_we = 1; ad_wd = d;
        @(posedge clk); #0.2 ad_we = 0;
    endtask

    task automatic send_token(input [255:0] t);
        for (int i = 7; i >= 0; i--) authdata_write(t[i*32 +: 32]);
    endtask

    task automatic wait_auth_idle();
        int n = 0;
        while (authbusy && n < 100000) begin @(posedge clk); n++; end
        repeat (2) @(posedge clk);
    endtask

    task automatic wait_sha();
        logic [31:0] s;
        do bus.apb_read(A_STATUS, s); while (s[16] || s[17]);
    endtask

    // hash one padded message (nblk blocks from the vector file) through APB
    task automatic sha_msg(input int fd, output logic [255:0] dig, input bit poke_auth = 0);
        int nblk, r; logic [511:0] blk; logic [31:0] s, w;
        r = $fscanf(fd, "%h", nblk);
        for (int b = 0; b < nblk; b++) begin
            r = $fscanf(fd, "%h", blk);
            do bus.apb_read(A_STATUS, s); while (s[17]);   // wait until MSG is free
            for (int i = 0; i < 16; i++) bus.apb_write(A_MSG + 4*i, blk[511-32*i -: 32]);
            bus.apb_write(A_SCTRL, (b == 0) ? 32'h3 : 32'h2);
            if (poke_auth && b == 0) fork send_token(TOKEN); join_none
        end
        wait_sha();
        for (int i = 0; i < 8; i++) begin bus.apb_read(A_DIG + 4*i, w); dig[255-32*i -: 32] = w; end
    endtask

    logic [7:0] bad_codes [0:3] = '{8'h00, 8'hFF, 8'hA4, 8'h5B};
    logic [31:0] rd;
    logic [255:0] dig, exp;
    int fd, nmsg, r;

    initial begin
        bus.init();
        por();

        // ---- T1
        $display("SEC-T1 register test");
        soc_sec_regs_check_all(32'h0);

        // ---- T2
        $display("SEC-T2 lifecycle decode");
        check(lc_prod && !authed && !sba_en, "T2 before otp_valid: locked");
        bus.apb_check(A_STATUS, 32'h1, 32'h1F, "T2 STATUS before valid = PROD");
        lc = 8'hA5; otp_valid = 1; @(posedge clk);
        check(!lc_prod && authed && sba_en, "T2 DEV open");
        bus.apb_check(A_STATUS, 32'h18, 32'h1F, "T2 STATUS DEV");
        lc = 8'hC3; @(posedge clk);
        check(!lc_prod && !authed && !sba_en, "T2 RMA locked until token");
        bus.apb_check(A_STATUS, 32'h0A, 32'h1F, "T2 STATUS RMA");
        lc = 8'h5A; @(posedge clk);
        check(lc_prod && !authed && !sba_en, "T2 PROD locked");
        check(viol_cnt == 0, "T2 no violation for valid codes");
        foreach (bad_codes[i]) begin
            lc = bad_codes[i]; @(posedge clk);
            check(lc_prod && !authed && !sba_en, $sformatf("T2 code %02h treated as PROD", bad_codes[i]));
            bus.apb_check(A_STATUS, 32'h0D, 32'h1F, $sformatf("T2 STATUS code %02h", bad_codes[i]));
        end
        check(viol_cnt == 1, "T2 one violation pulse for bad codes (until POR)");

        // ---- T3
        $display("SEC-T3 software SHA-256");
        lc = 8'h5A;
        fd = $fopen("sha_vectors.hex", "r");
        r = $fscanf(fd, "%h", nmsg);
        for (int m = 0; m < 20; m++) begin
            sha_msg(fd, dig);
            r = $fscanf(fd, "%h", exp);
            check(dig === exp, $sformatf("T3 msg %0d digest %h exp %h", m, dig, exp));
        end

        // ---- T4
        $display("SEC-T4 PROD ignores authdata");
        send_token(TOKEN);
        repeat (100) @(posedge clk);
        check(!authed && !sba_en && ad_rd[3:0] == 0 && dut.auth_req == 0, "T4 PROD token ignored");

        // ---- T5
        $display("SEC-T5 RMA token authentication");
        lc = 8'hC3; @(posedge clk);
        send_token(~TOKEN);
        while (!dut.auth_wait) @(posedge clk);
        check(authbusy, "T5 authbusy during the wait");
        check(dut.auth_wait, "T5 lock-out wait after a failure");
        authdata_write(32'h1234_5678);               // dropped during the wait
        check(ad_rd[3:0] == 0, "T5 authdata ignored during the wait");
        wait_auth_idle();
        check(!authed && ad_rd[11:8] == 1, "T5 wrong token: fail count 1");
        bus.apb_check(A_IS, 32'h2, 32'hE, "T5 IS.AUTH_FAIL");
        bus.apb_write(A_IS, 32'hF);
        send_token(~TOKEN);
        wait_auth_idle();
        check(ad_rd[11:8] == 2, "T5 second wrong token counted");
        send_token(TOKEN);
        wait_auth_idle();
        check(authed && sba_en && !lc_prod, "T5 right token unlocks (SBA enabled in RMA)");
        bus.apb_check(A_STATUS, 32'h1A, 32'h1F, "T5 STATUS DBG_UNLOCKED");
        bus.apb_check(A_IS, 32'h4, 32'h4, "T5 IS.AUTH_OK");
        check(dut.tok == 0, "T5 token zeroized");
        sys_reset();
        check(authed, "T5 unlock survives system reset");
        bus.apb_write(A_IS, 32'hF);

        // ---- T6
        $display("SEC-T6 authentication during a software hash");
        por(); lc = 8'hC3; otp_valid = 1;
        for (int m = 0; m < 6; m++) begin
            sha_msg(fd, dig, 1);
            r = $fscanf(fd, "%h", exp);
            check(dig === exp, $sformatf("T6 msg %0d digest with auth interleaved", m));
            wait_auth_idle();
            if (m == 0) check(authed, "T6 auth ok while software hashes");
        end

        // ---- T7
        $display("SEC-T7 lock-out");
        por(); viol_cnt = 0; lc = 8'hC3;
        for (int k = 0; k < 8; k++) begin send_token(~TOKEN ^ k); wait_auth_idle(); end
        check(ad_rd[16] && ad_rd[11:8] == 8, "T7 locked out after 8 failures");
        check(viol_cnt == 1, "T7 sec_viol pulse on lock-out");
        bus.apb_check(A_STATUS, 32'h2A, 32'h2F, "T7 STATUS.AUTH_LOCKOUT");
        send_token(TOKEN); wait_auth_idle();
        check(!authed, "T7 right token ignored while locked out");
        sys_reset();
        check(ad_rd[16], "T7 lock-out survives system reset");
        por(); lc = 8'hC3;
        check(!ad_rd[16] && ad_rd[11:8] == 0, "T7 POR clears lock-out");

        // ---- T8
        $display("SEC-T8 key lock and boot record");
        for (int i = 0; i < 8; i++)
            bus.apb_check(A_ROT + 4*i, rot_hash[255-32*i -: 32], 32'hFFFFFFFF, "T8 ROT_HASH visible");
        bus.apb_check(A_MINV, min_ver, 32'hFFFFFFFF, "T8 MIN_VERSION visible");
        bus.apb_write(A_BREC, 32'hB007_0001);
        bus.apb_write(A_BREC, 32'h0000_FFFF, 4'b0011);           // partial write ignored
        bus.apb_check(A_BSTAT, 32'hB007_0001, 32'hFFFFFFFF, "T8 BOOT_STAT written");
        bus.apb_write(A_CTRL, 32'h3);
        for (int i = 0; i < 8; i++)
            bus.apb_check(A_ROT + 4*i, 32'h0, 32'hFFFFFFFF, "T8 ROT_HASH hidden");
        bus.apb_check(A_MINV, 32'h0, 32'hFFFFFFFF, "T8 MIN_VERSION hidden");
        bus.apb_write(A_BREC, 32'hDEAD_BEEF);
        bus.apb_check(A_BSTAT, 32'hB007_0001, 32'hFFFFFFFF, "T8 BOOT_LOCK blocks record");
        bus.apb_write(A_CTRL, 32'h0);
        bus.apb_check(A_CTRL, 32'h3, 32'h3, "T8 locks cannot be cleared by software");
        sys_reset();
        bus.apb_check(A_BSTAT, 32'hB007_0001, 32'hFFFFFFFF, "T8 BOOT_STAT survives system reset");
        bus.apb_check(A_CTRL, 32'h0, 32'h3, "T8 system reset releases locks");
        bus.apb_check(A_ROT, rot_hash[255:224], 32'hFFFFFFFF, "T8 ROT_HASH visible after reset");

        // ---- T9
        $display("SEC-T9 interrupt");
        check(!irq, "T9 irq low");
        bus.apb_write(A_IE, 32'h1);
        bus.apb_write(A_SCTRL, 32'h3);
        wait_sha();
        check(irq, "T9 SHA_DONE raises irq");
        bus.apb_write(A_IS, 32'h1);
        check(!irq, "T9 W1C clears irq");

        bus.report("tb_soc_sec");
        $finish;
    end
    initial begin #20000000; $display("TB_RESULT: FAIL timeout"); $finish; end
endmodule
