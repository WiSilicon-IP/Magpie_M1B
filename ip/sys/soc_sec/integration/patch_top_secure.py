#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
"""Reference wiring of soc_sec into magpie_soc_top (SECURE parameter).

The integration lane owns soc/rtl/magpie_soc_top.v; this script is the secure
lane's executable description of the hook-up, applied on a test branch
(develop v1.4 + lane/xip) to run soc/dv/secboot. Usage: patch_top_secure.py ROOT
Not wired here (integration resource map): safety_evt[5] <- sec_viol (pulse),
safety WDT lc_prod_i <- sec_lc_prod (HSR-WDT-06).
"""
import sys

p = sys.argv[1] + "/soc/rtl/magpie_soc_top.v"
s = open(p).read()


def rep(old, new, count=1):
    global s
    if old not in s:
        sys.exit("patch_top_secure: anchor not found:\n" + old)
    s = s.replace(old, new, count)


rep("""    parameter        FLASH_LINE_CRC = 0
) (""", """    parameter        FLASH_LINE_CRC = 0,
    // Security (ASIL B plan R13-R15, soc_sec in APB slot 10, PLIC 12). 0 = no logic.
    // 1 = lifecycle-gated debug (dm AUTH=1), RMA token unlock, hardware SHA-256,
    //     boot record; RESET_PC must be in the boot ROM and PMP_ENTRIES >= 4.
    parameter        SECURE = 0
) (""")
rep("""    input  wire [3:0]  qspi_io_i,
""", """    input  wire [3:0]  qspi_io_i,
    // OTP / eFuse values (SECURE = 1, AOU-OTP-1; ignored otherwise). lc_state_i:
    // 0xA5 DEV, 0x5A PROD, 0xC3 RMA, anything else = PROD.
    input  wire [7:0]   lc_state_i,
    input  wire         otp_valid_i,
    input  wire [255:0] otp_rot_key_hash_i,
    input  wire [255:0] otp_dbg_unlock_hash_i,
    input  wire [31:0]  otp_min_version_i,
""")
rep("""                       NSLV = (FLASH_XIP != 0) ? 9 : 8;""",
    """                       NSLV = (SECURE != 0) ? 11 : (FLASH_XIP != 0) ? 9 : 8;""")
rep("""    dtm u_dtm (
        .clk(clk), .rst(!por_rst_n), .sys_rst_n(sys_rst_n),""",
    """    wire        sec_auth_ok, sec_authbusy, sec_sba_en, sec_ad_we, sec_lc_prod, sec_viol, irq_sec;
    wire [31:0] sec_ad_wd, sec_ad_rd;
    dtm #(.AUTH(SECURE)) u_dtm (
        .clk(clk), .rst(!por_rst_n), .sys_rst_n(sys_rst_n),""")
rep("""        .dmi_reads(dmi_reads_unused), .dmi_writes(dmi_writes_unused)
    );""", """        .dmi_reads(dmi_reads_unused), .dmi_writes(dmi_writes_unused),
        .auth_ok_i(sec_auth_ok), .authbusy_i(sec_authbusy), .sba_en_i(sec_sba_en),
        .authdata_we_o(sec_ad_we), .authdata_wdata_o(sec_ad_wd), .authdata_rdata_i(sec_ad_rd)
    );""")
rep("""    assign irq_src = {6'b0, irq_xip,""", """    // ------------------------------------------- APB slot 10: security controller
    generate if (SECURE != 0) begin : g_sec
        soc_sec u_sec (
            .clk(clk), .por_rst_n(por_rst_n), .sys_rst_n(sys_rst_n),
            .psel(psel[10]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
            .pwdata(pwdata), .pstrb(pstrb),
            .prdata(prdata[10*32 +: 32]), .pready(pready[10]), .pslverr(pslverr[10]),
            .lc_state_i(lc_state_i), .otp_valid_i(otp_valid_i),
            .otp_rot_key_hash_i(otp_rot_key_hash_i), .otp_dbg_unlock_hash_i(otp_dbg_unlock_hash_i),
            .otp_min_version_i(otp_min_version_i),
            .dbg_authenticated_o(sec_auth_ok), .dbg_authbusy_o(sec_authbusy), .dbg_sba_en_o(sec_sba_en),
            .dbg_authdata_we_i(sec_ad_we), .dbg_authdata_wdata_i(sec_ad_wd), .dbg_authdata_rdata_o(sec_ad_rd),
            .lc_prod_o(sec_lc_prod), .sec_viol_o(sec_viol), .irq_o(irq_sec)
        );
        // slot 9 (safety WDT, not yet merged) and slot 8 without FLASH_XIP: error response
        assign prdata[9*32 +: 32] = 32'h0; assign pready[9] = 1'b1; assign pslverr[9] = 1'b1;
        if (FLASH_XIP == 0) begin : g_noslot8
            assign prdata[8*32 +: 32] = 32'h0; assign pready[8] = 1'b1; assign pslverr[8] = 1'b1;
        end
    end else begin : g_nosec
        assign sec_auth_ok = 1'b1; assign sec_authbusy = 1'b0; assign sec_sba_en = 1'b1;
        assign sec_ad_rd = 32'h0; assign sec_lc_prod = 1'b0; assign sec_viol = 1'b0; assign irq_sec = 1'b0;
    end endgenerate
    // synthesis translate_off
    initial if (SECURE != 0 && (RESET_PC >= 4 * ROM_WORDS || PMP_ENTRIES < 4))
        $fatal(1, "magpie_soc_top: SECURE needs RESET_PC inside the boot ROM and PMP_ENTRIES >= 4");
    // synthesis translate_on

    assign irq_src = {3'b0, irq_sec, 2'b0, irq_xip,""")
rep("""irq_xip, irq_berr, irq_can, irq_wdt, irq_timer, irq_gpio, irq_spi, irq_i2c, irq_uart};""",
    """irq_xip, irq_berr, irq_can, irq_wdt, irq_timer, irq_gpio, irq_spi, irq_i2c, irq_uart};""")
open(p, "w").write(s)

f = sys.argv[1] + "/soc/rtl/magpie_soc.f"
t = open(f).read()
if "soc_sec.f" not in t:
    t = t.replace("soc/rtl/magpie_soc_top.v", "-f ip/sys/soc_sec/rtl/soc_sec.f\nsoc/rtl/magpie_soc_top.v")
    open(f, "w").write(t)
print("magpie_soc_top: SECURE wiring applied")
