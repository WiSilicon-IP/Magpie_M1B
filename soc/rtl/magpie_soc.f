// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Magpie_M1B baseline SoC filelist (paths relative to repo root; use with -f after cd to root or via sed)
-f rtl/filelist.f
rtl/axil_bridge.v
soc/rtl/clint.v
soc/rtl/dm.v
soc/rtl/dtm.v
ip/bus/axi_xbar/rtl/axi_xbar_decerr.v
ip/bus/axi_xbar/rtl/axi_xbar.v
ip/bus/axi2apb/rtl/axi2apb.v
-f ip/periph/apb_uart/rtl/apb_uart.f
-f ip/periph/apb_gpio/rtl/apb_gpio.f
-f ip/periph/apb_timer/rtl/apb_timer.f
-f ip/periph/apb_wdt/rtl/apb_wdt.f
-f ip/periph/apb_i2c/rtl/apb_i2c.f
-f ip/periph/apb_spi/rtl/apb_spi.f
-f ip/periph/apb_can/rtl/apb_can.f
-f ip/periph/xip_qspi/rtl/xip_qspi.f
soc/rtl/soc_ifetch64.v
soc/rtl/soc_mem.v
-f ip/sys/soc_mem/rtl/soc_mem_t28.f
soc/rtl/soc_rstgen.v
soc/rtl/axi4_to_reg.v
soc/rtl/soc_mem_fastpath.v
soc/rtl/soc_icache.v
soc/rtl/soc_plic.v
soc/rtl/soc_icg.v
soc/rtl/soc_sysctl.v
soc/rtl/magpie_m1b_soc_top.v
