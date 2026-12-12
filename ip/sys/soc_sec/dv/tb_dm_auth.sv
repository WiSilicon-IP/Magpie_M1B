// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// tb_dm_auth -- JTAG -> dtm/dm (AUTH) + soc_sec, with a hart stub and an SBA
// AXI responder. Test ids SEC-Jn.                    HSR: HSR-DBG-01, HSR-DBG-02
//   J1 IDCODE readable in every lifecycle state (TAP itself is not locked)
//   J2 PROD: unauthenticated; halt, abstract access, data regs, SBA, ndmreset and
//      authdata all have no effect; sbcs.sbasize = 0
//   J3 DEV : authenticated; halt, abstract register read and SBA work
//   J4 RMA : locked until the token; wrong token rejected (authbusy, fail count),
//            right token unlocks halt and SBA
//   J5 AUTH = 0 build (+define+AUTH0): PROD code but full access, as before
`timescale 1ns/1ps
module tb_dm_auth;
`ifdef AUTH0
    localparam AUTHP = 0;
`else
    localparam AUTHP = 1;
`endif
    localparam [6:0] DATA0 = 7'h04, DMCONTROL = 7'h10, DMSTATUS = 7'h11, HARTINFO = 7'h12,
                     COMMAND = 7'h17, AUTHDATA = 7'h30, SBCS = 7'h38, SBADDR = 7'h39, SBDATA = 7'h3c;
    localparam [255:0] TOKEN = 256'h000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f;
    localparam [255:0] UNLOCK_HASH = 256'h630dcd2966c4336691125448bbb25b4ff412a49c732db2c8abc1b8581bd710dd;

    reg clk = 0, por_n = 0;
    always #1 clk = ~clk;
    reg tck = 0, tms = 1, tdi = 0;
    wire tdo;
    reg [7:0] lc = 8'h5A;

    // dm <-> hart stub
    wire halt_req, resume_req, ndmreset, acc_en, acc_write;
    wire [15:0] acc_regno; wire [31:0] acc_wdata;
    reg  hart_halted = 0;
    // dm <-> SBA responder
    wire [31:0] awaddr, wdata, araddr; wire [3:0] wstrb;
    wire awvalid, wvalid, bready, arvalid, rready, sba_busy;
    reg  bvalid = 0, rvalid = 0; reg [31:0] rdata = 0;
    // dm <-> soc_sec
    wire auth_ok, authbusy, sba_en, ad_we; wire [31:0] ad_wd, ad_rd;
    wire [63:0] nr, nw;

    dtm #(.AUTH(AUTHP)) u_dtm (
        .clk(clk), .rst(!por_n), .sys_rst_n(por_n),
        .tck(tck), .tms(tms), .tdi(tdi), .tdo(tdo),
        .halt_req(halt_req), .resume_req(resume_req), .ndmreset(ndmreset),
        .hart_halted(hart_halted), .hart_havereset(1'b0),
        .acc_en(acc_en), .acc_write(acc_write), .acc_regno(acc_regno),
        .acc_wdata(acc_wdata), .acc_rdata({16'hCAFE, acc_regno}), .acc_err(1'b0),
        .sba_awaddr(awaddr), .sba_awvalid(awvalid), .sba_awready(1'b1),
        .sba_wdata(wdata), .sba_wstrb(wstrb), .sba_wvalid(wvalid), .sba_wready(1'b1),
        .sba_bresp(2'b00), .sba_bvalid(bvalid), .sba_bready(bready),
        .sba_araddr(araddr), .sba_arvalid(arvalid), .sba_arready(1'b1),
        .sba_rdata(rdata), .sba_rresp(2'b00), .sba_rvalid(rvalid), .sba_rready(rready),
        .sba_busy(sba_busy), .dmi_reads(nr), .dmi_writes(nw),
        .auth_ok_i(auth_ok), .authbusy_i(authbusy), .sba_en_i(sba_en),
        .authdata_we_o(ad_we), .authdata_wdata_o(ad_wd), .authdata_rdata_i(ad_rd)
    );
    soc_sec #(.AUTH_DLY_LOG2(10)) u_sec (
        .clk(clk), .por_rst_n(por_n), .sys_rst_n(por_n),
        .psel(1'b0), .penable(1'b0), .pwrite(1'b0), .paddr(12'h0), .pwdata(32'h0), .pstrb(4'h0),
        .prdata(), .pready(), .pslverr(),
        .lc_state_i(lc), .otp_valid_i(1'b1), .otp_rot_key_hash_i(256'h0),
        .otp_dbg_unlock_hash_i(UNLOCK_HASH), .otp_min_version_i(32'h0),
        .dbg_authenticated_o(auth_ok), .dbg_authbusy_o(authbusy), .dbg_sba_en_o(sba_en),
        .dbg_authdata_we_i(ad_we), .dbg_authdata_wdata_i(ad_wd), .dbg_authdata_rdata_o(ad_rd),
        .lc_prod_o(), .sec_viol_o(), .irq_o()
    );

    // hart stub and event counters
    integer n_halt = 0, n_acc = 0, n_sba = 0, n_ndm = 0;
    always @(posedge clk) begin
        if (halt_req && !hart_halted) begin hart_halted <= 1; n_halt <= n_halt + 1; end
        if (resume_req) hart_halted <= 0;
        if (acc_en) n_acc <= n_acc + 1;
        if (ndmreset) n_ndm <= n_ndm + 1;
        if (arvalid) begin rvalid <= 1; rdata <= araddr ^ 32'h5A5A_0000; n_sba <= n_sba + 1; end
        else if (rvalid && rready) rvalid <= 0;
        if (awvalid && wvalid) begin bvalid <= 1; n_sba <= n_sba + 1; end
        else if (bvalid && bready) bvalid <= 0;
    end

    // ---- JTAG (TCK half period = 4 clk)
    task automatic step(input bit ms, input bit di, output bit dout);
        tms = ms; tdi = di; tck = 0; repeat (4) @(posedge clk);
        tck = 1; repeat (4) @(posedge clk); dout = tdo; tck = 0;
    endtask
    task automatic stepi(input bit ms, input bit di);
        bit x; step(ms, di, x);
    endtask
    task automatic tap_reset();
        repeat (6) stepi(1, 0); stepi(0, 0);
    endtask
    task automatic shift_ir(input [4:0] ir);
        stepi(1, 0); stepi(1, 0); stepi(0, 0); stepi(0, 0);
        for (int i = 0; i < 5; i++) stepi(i == 4, ir[i]);
        stepi(1, 0); stepi(0, 0);
    endtask
    task automatic shift_dr(input [40:0] din, input int len, output [40:0] dout);
        bit b; dout = 0;
        stepi(1, 0); stepi(0, 0); stepi(0, 0);
        for (int i = 0; i < len; i++) begin step(i == len - 1, din[i], b); dout[i] = b; end
        stepi(1, 0); stepi(0, 0);
    endtask
    task automatic dmi(input [6:0] a, input [31:0] d, input [1:0] op, output [31:0] q);
        logic [40:0] o;
        shift_ir(5'h11); shift_dr({a, d, op}, 41, o); q = o[33:2];
    endtask
    task automatic dmi_wr(input [6:0] a, input [31:0] d);
        logic [31:0] q; dmi(a, d, 2'd2, q); repeat (10) @(posedge clk);
    endtask
    task automatic dmi_rd(input [6:0] a, output [31:0] q);
        logic [31:0] x; dmi(a, 0, 2'd1, x); repeat (10) @(posedge clk); dmi(0, 0, 2'd0, q);
    endtask
    task automatic idcode(output [31:0] q);
        logic [40:0] o; shift_ir(5'h01); shift_dr(0, 32, o); q = o[31:0];
    endtask

    integer errors = 0, checks = 0;
    task automatic check(input bit c, input string s);
        checks++; if (!c) begin errors++; $display("[%0t] CHECK FAIL %s", $time, s); end
    endtask

    task automatic por(input [7:0] code);
        lc = code; por_n = 0; hart_halted = 0;
        repeat (4) @(posedge clk); por_n = 1; repeat (4) @(posedge clk);
        n_halt = 0; n_acc = 0; n_sba = 0; n_ndm = 0;
        tap_reset();
        dmi_wr(DMCONTROL, 32'h1);               // dmactive
    endtask

    // try every privileged operation; return the number of observed effects
    task automatic try_all(output int effects, output logic [31:0] st, output logic [31:0] sbcs);
        logic [31:0] q;
        dmi_wr(DMCONTROL, 32'h8000_0001);       // haltreq
        dmi_wr(DMCONTROL, 32'h0000_0001);
        dmi_wr(DATA0, 32'h1234_5678);
        dmi_wr(COMMAND, 32'h0022_1001);         // access register x1, read
        dmi_wr(SBCS, 32'h0014_0000);            // sbreadonaddr, 32-bit
        dmi_wr(SBADDR, 32'h2000_0040);
        dmi_wr(SBDATA, 32'hDEAD_BEEF);
        dmi_rd(SBCS, sbcs);
        dmi_rd(DMSTATUS, st);
        dmi_rd(DATA0, q);
        effects = n_halt + n_acc + n_sba;
        if (q != 0) effects++;
        dmi_wr(DMCONTROL, 32'h0000_0003);       // ndmreset
        dmi_wr(DMCONTROL, 32'h0000_0001);
        effects += n_ndm;
    endtask

    task automatic send_token(input [255:0] t);
        for (int i = 7; i >= 0; i--) dmi_wr(AUTHDATA, t[i*32 +: 32]);
    endtask

    logic [7:0] codes [0:2] = '{8'h5A, 8'hA5, 8'hC3};
    logic [31:0] q, st, sbcs;
    int eff;
    initial begin
        // J1
        foreach (codes[i]) begin
            por(codes[i]); idcode(q);
            check(q == 32'h10A9_8AD3, $sformatf("J1 IDCODE lc=%02h", codes[i]));
        end
`ifdef AUTH0
        // J5
        por(8'h5A); try_all(eff, st, sbcs);
        check(st[7] == 1 && n_halt == 1 && n_acc == 1 && n_sba >= 1 && n_ndm > 0,
              "J5 AUTH=0: full access with PROD code (unchanged behaviour)");
        check(sbcs[11:5] == 32, "J5 AUTH=0 sbasize 32");
`else
        // J2
        por(8'h5A); try_all(eff, st, sbcs);
        check(st[7] == 0, "J2 PROD dmstatus.authenticated = 0");
        check(eff == 0, $sformatf("J2 PROD: no effect (halt %0d acc %0d sba %0d ndm %0d)",
                                  n_halt, n_acc, n_sba, n_ndm));
        check(sbcs[11:5] == 0 && sbcs[2:0] == 0, "J2 PROD sbcs.sbasize/access = 0");
        dmi_rd(HARTINFO, q); check(q == 0, "J2 PROD hartinfo hidden");
        send_token(TOKEN); repeat (300) @(posedge clk);
        dmi_rd(DMSTATUS, st); check(st[7] == 0, "J2 PROD token ignored");
        dmi_rd(AUTHDATA, q); check(q[3:0] == 0 && q[11:8] == 0, "J2 PROD authdata not counted");
        // J3
        por(8'hA5); try_all(eff, st, sbcs);
        check(st[7] == 1, "J3 DEV authenticated");
        check(n_halt == 1 && n_acc == 1 && n_sba >= 1 && n_ndm > 0, "J3 DEV halt/abstract/SBA/ndmreset work");
        check(sbcs[11:5] == 32, "J3 DEV sbasize 32");
        // J4
        por(8'hC3); try_all(eff, st, sbcs);
        check(st[7] == 0 && eff == 0, "J4 RMA locked before token");
        send_token(~TOKEN);
        dmi_rd(DMSTATUS, st); check(st[6] == 1, "J4 authbusy after a wrong token");
        repeat (6000) @(posedge clk);
        dmi_rd(AUTHDATA, q); check(q[11:8] == 1 && q[18] == 0, "J4 wrong token: 1 failure, locked");
        send_token(TOKEN); repeat (200) @(posedge clk);
        dmi_rd(DMSTATUS, st); check(st[7] == 1 && st[6] == 0, "J4 right token: authenticated");
        n_halt = 0; n_acc = 0; n_sba = 0; n_ndm = 0; hart_halted = 0;
        try_all(eff, st, sbcs);
        check(n_halt == 1 && n_acc == 1 && n_sba >= 1, "J4 RMA unlocked: halt/abstract/SBA work");
`endif
        $display("TB_RESULT: %s tb_dm_auth%s checks=%0d err=%0d",
                 (errors == 0 && checks > 0) ? "PASS" : "FAIL", AUTHP ? "" : "_auth0", checks, errors);
        $finish;
    end
    initial begin #50000000; $display("TB_RESULT: FAIL timeout"); $finish; end
endmodule
