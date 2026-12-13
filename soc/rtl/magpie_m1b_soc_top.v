// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// magpie_m1b_soc_top.v -- Magpie_M1B v2 reference SoC
// -----------------------------------------------------------------------------
//   cpu_m1b_top (RV32IMC+Zb*+Zicond, frozen M1A core)
//     -> axil_bridge (native valid/ready -> AXI4-Lite, M1A proven)
//     -> AXI4 tie-off (len 0, INCR, size 2)  m0 = I-side, m1 = D-side
//   axi_xbar 3M x 5S   (I-side reaches ROM + SRAM only)
//     s0 Boot ROM  0x0000_0000  16 KB   soc_mem (READ_ONLY)
//     s1 SRAM      0x2000_0000 128 KB   soc_mem
//     s2 CLINT     0x0200_0000  64 KB   clint   (M1A)
//     s3 PLIC      0x0C00_0000  64 MB   soc_plic (level gateways, 15 sources)
//     s4 APB       0x1000_0000  64 KB   axi2apb, 4 KB slots:
//        0 UART  1 I2C  2 SPI  3 GPIO  4 TIMER  5 WDT  6 CAN  7 SYSCTL
//   PLIC sources: 1 UART 2 I2C 3 SPI 4 GPIO 5 TIMER 6 WDT 7 CAN 8 BUS-ERROR
//   FLASH_XIP = 1 (SoC v2.0): s5 QSPI flash XIP 0x3000_0000 16 MB (I + D side),
//     xip_qspi registers APB slot 8 (0x1000_8000), PLIC source 9
//   ICACHE_BYTES != 0 (SoC v2.0 M4, needs FLASH_XIP = 1): soc_icache on the fetch slow
//     path in front of axil_bridge, line refills (INCR8) on xbar m0
//   JTAG -> dtm (DTM + DM, M1A); ndmreset and WDT reset go through soc_rstgen.
//   Bus errors (AXI SLVERR/DECERR) are recorded in SYSCTL and raise PLIC
//   source 8: the frozen M1A core has no bus-error input (imprecise reporting).
// =============================================================================
module magpie_m1b_soc_top #(
    parameter [31:0] RESET_PC   = 32'h0000_0000,
    parameter        ROM_HEX    = "",
    parameter        SRAM_HEX   = "",
    parameter integer ROM_WORDS  = 4096,     // 16 KB
    parameter integer SRAM_WORDS = 32768,    // 128 KB
    parameter integer ISSUE_WIDTH = 1,
    parameter integer FETCH64 = 0,
    parameter integer MEM_READ_LATENCY = 0,  // 1 when u_rom/u_sram are soc_mem_t28 (sync-read macros)
    parameter        RV32A       = 0,
    parameter        PMP_ENTRIES = 0,
    parameter PMP_GRANULARITY = 0,
    // Dual-core lockstep. 0 = original single core (default; no extra logic is built).
    // 1 = add the shadow core + comparator (cpu_m1b_lockstep) beside u_cpu.
    parameter        LOCKSTEP        = 0,
    parameter integer LOCKSTEP_OFFSET = 2,
    parameter        LOCKSTEP_SHADOW_BP = 0,
    // SEC-DED (39,32) ECC on ROM and SRAM (needs MEM_READ_LATENCY = 1). 0 = no ECC (default).
    parameter        MEM_ECC = 0,
    // Memory fast path (v1.4, ADR-0031). 0 = ROM / SRAM behind the AXI interconnect (v1.3b).
    // 1 = the CPU reaches ROM and SRAM directly: fetch and data read wait 1 cycle, data write 0
    //     (with MEM_READ_LATENCY = 1). Peripherals and the debugger SBA path are unchanged.
    parameter        MEM_FASTPATH = 0,
    // 1 = register the fetch address before the memory (fetch waits 2 cycles; timing fallback)
    parameter        FASTPATH_FETCH_REG = 0,
    // HSR-MEM-05: background ECC scrubber in ROM and SRAM (needs MEM_ECC = 1). 0 = not built.
    parameter        MEM_SCRUB = 0,
    // HSR-CPU-06: non-maskable interrupt into the core as a safety reaction. 0 = not built
    // (the core's nmi input is ignored and SAFETY_NMI_EN has no effect).
    parameter        SAFETY_NMI = 0,
    // HSR-SYS-04/05: use the ext_safety_req_i and test_mode_i pins. 0 = both ignored.
    parameter        SAFETY_PINS = 0,
    // HSR-SYS-08: soc_rstgen takes the watchdog's asynchronous requests (works with clk stopped).
    parameter        SAFETY_WDT_ASYNC = 0,
    // HSR-CPU-05 / HSR-MEM-04: bus error responses (AXI SLVERR / DECERR, uncorrectable ECC word)
    // raise precise instruction / load / store access faults in the core. 0 = v1.4 behaviour:
    // errors are only recorded in SYSCTL BERR (imprecise) and the core uses the data.
    parameter        BUS_ERR_EN = 0,
    // R16/R19: apb_wdt SAFETY=1 (window / sequence / clock-stop-safe failure state). 0 = v1.4 watchdog.
    // Requires SAFETY_WDT_ASYNC = 1.
    parameter        SAFETY_WDT = 0,
    // SoC v2.0: QSPI flash XIP controller (ip/periph/xip_qspi) as AXI slave s5
    // 0x3000_0000 / 16 MB (reachable from the I-side), registers in APB slot 8
    // (0x1000_8000), PLIC source 9. 0 = v1.4 behaviour (QSPI pins idle).
    parameter        FLASH_XIP = 0,
    // ASIL B R4 (HSR-XIP-03): per-line CRC-32C check in xip_qspi (needs FLASH_XIP=1)
    parameter        FLASH_LINE_CRC = 0,
    // SoC v2.0 M4: XIP instruction cache (soc/rtl/soc_icache.v) size in bytes, power of two
    // >= 128 (16384 = 16 KB). 0 = no cache (v1.4 fetch path). Needs FLASH_XIP = 1.
    // Built with PARITY = 1 and DIRECT = 0 (every hit is tag/parity checked before use,
    // HSR-XIP-01): the zero-wait acknowledge needs the core's SYNC_ACK port, not in this core.
    parameter integer ICACHE_BYTES = 0,
    parameter integer RF_LATCH=0, IBUF_LATCH=0,
    parameter integer Y_CARRY_SELECT=0, PIPELINED_BTB=0, MUL_FAST_WB=0, IBUF_SPARSE=0,
    parameter integer DBG_PARALLEL=0, INSTRET_FAST=0, TRIGGER_EARLY=0, STALL_PARALLEL=0
) (
    input  wire        clk,
    input  wire        por_n,
    // JTAG
    input  wire        tck,
    input  wire        tms,
    input  wire        tdi,
    output wire        tdo,
    // UART
    output wire        uart_tx_o,
    input  wire        uart_rx_i,
    // GPIO
    input  wire [31:0] gpio_i,
    output wire [31:0] gpio_o,
    output wire [31:0] gpio_oe,
    // SPI (master or slave; pad enables for bidirectional pins)
    output wire        spi_sck_o,
    output wire        spi_sck_oe,
    input  wire        spi_sck_i,
    output wire        spi_mosi_o,
    output wire        spi_mosi_oe,
    input  wire        spi_mosi_i,
    output wire        spi_miso_o,
    output wire        spi_miso_oe,
    input  wire        spi_miso_i,
    output wire [3:0]  spi_cs_n_o,
    output wire        spi_cs_n_oe,
    input  wire        spi_cs_n_i,
    // I2C (open drain: *_oe = 1 drives low)
    output wire        i2c_scl_o,
    output wire        i2c_scl_oe,
    input  wire        i2c_scl_i,
    output wire        i2c_sda_o,
    output wire        i2c_sda_oe,
    input  wire        i2c_sda_i,
    // CAN
    output wire        can_tx_o,
    input  wire        can_rx_i,
    // QSPI flash (FLASH_XIP = 1; idle: CS high, SCK low, IO driven 4'b1100 / oe 4'b1101)
    output wire        qspi_sck_o,
    output wire        qspi_cs_n_o,
    output wire [3:0]  qspi_io_o,
    output wire [3:0]  qspi_io_oe,
    input  wire [3:0]  qspi_io_i,
    // status / debug
    output wire        trap,
    output wire        cpu_clk_en,
    output wire [2:0]  rst_cause,
    output wire [31:0] dbg_pc,
    output wire [31:0] dbg_instr,
    // safety error, dual rail: 2'b01 = no error (lockstep mismatch or uncorrectable
    // memory error; stays 2'b01 when LOCKSTEP = 0 and MEM_ECC = 0). Sticky until
    // firmware clears SAFETY_STAT; survives the system reset the error causes.
    output wire [1:0]  safety_err_o,
    // Used only when SAFETY_PINS = 1 (otherwise ignored and may be left open):
    input  wire        ext_safety_req_i,   // integrator's clock / voltage monitor etc. (async, active high)
    input  wire        test_mode_i         // scan / test mode active
);
    localparam integer NM = 3, NS = (FLASH_XIP != 0) ? 6 : 5, IDW = 4, SIDW = 6,
                       NSLV = (FLASH_XIP != 0) ? 9 : 8;
    // HSR-MEM-07: the boot-ROM decode window follows ROM_WORDS (4096 -> 16 KB, 8192 -> 32 KB).
    localparam [31:0] ROM_MASK = ~(ROM_WORDS * 4 - 1);
    // SRAM decode window follows SRAM_WORDS (32768 -> 128 KB, the fixed window before); the AXI crossbar
    // and the memory fast path use the same ROM / SRAM windows.
    localparam [31:0] SRAM_MASK = ~(SRAM_WORDS * 4 - 1);
    // xbar map; s5 = flash XIP window when FLASH_XIP = 1 (FLASH_XIP = 0: the v1.4 map)
    localparam [NS*32-1:0] XB_BASE = (FLASH_XIP != 0) ?
        {32'h3000_0000, 32'h1000_0000, 32'h0C00_0000, 32'h0200_0000, 32'h2000_0000, 32'h0000_0000} :
        {32'h1000_0000, 32'h0C00_0000, 32'h0200_0000, 32'h2000_0000, 32'h0000_0000};
    localparam [NS*32-1:0] XB_MASK = (FLASH_XIP != 0) ?
        {32'hFF00_0000, 32'hFFFF_0000, 32'hFC00_0000, 32'hFFFF_0000, SRAM_MASK, ROM_MASK} :
        {32'hFFFF_0000, 32'hFC00_0000, 32'hFFFF_0000, SRAM_MASK, ROM_MASK};
    // I-side (m0) reaches ROM + SRAM (+ flash)
    localparam [NM*NS-1:0] XB_CONN = (FLASH_XIP != 0) ?
        {6'b111111, 6'b111111, 6'b100011} : {5'b11111, 5'b11111, 5'b00011};
    // synopsys translate_off
    initial if (ICACHE_BYTES != 0 && FLASH_XIP == 0)
        $error("magpie_m1b_soc_top: ICACHE_BYTES != 0 requires FLASH_XIP = 1");
    // synopsys translate_on

    // ------------------------------------------------------------------ reset
    wire sys_rst_n, por_rst_n, wdt_rst, ndmreset, sb_busy;
    wire [3:0] rst_cause_clr, rst_cause_full;
    wire [15:0] safety_flags, safety_flags_clr, safety_evt_en, safety_nmi_en;
    wire [2:0] sys_flags, sys_flags_clr;
    wire       dbg_is_err, scrub_en, scrub_pass, safety_cfg_lock, irq_safety;
    wire [15:0] safety_inj_unused;         // [2]..[9]: to the bus parity / XIP / WDT / secure / I-cache / GPIO / Timer sources
    wire [3:0] scrub_exp;
    // HSR-SYS-04/05: test mode and external safety request pins (SAFETY_PINS = 1 only).
    // In test mode the lockstep comparison is masked, so mission-mode operation with
    // test_mode_i = 1 is itself reported as a safety error.
    wire       test_mode_s   = (SAFETY_PINS != 0) ? test_mode_i : 1'b0;
    wire       ext_req_pin   = (SAFETY_PINS != 0) ? ext_safety_req_i : 1'b0;
    reg  [1:0] ext_req_sync;               // asynchronous pin -> clk
    always @(posedge clk or negedge por_rst_n)
        if (!por_rst_n) ext_req_sync <= 2'b00; else ext_req_sync <= {ext_req_sync[0], ext_req_pin};
    wire       ext_req = ext_req_sync[1];
    wire [1:0] lockstep_err;               // dual rail from the checker (2'b01 = ok)
    wire       lockstep_cmp_en, lockstep_selftest, lockstep_err_clr, major_rst_en;
    wire       mem_ce, mem_ue, mem_err_sram;
    wire [31:0] mem_err_addr;
    wire [1:0] ecc_inject;
    wire       lockstep_bad = (lockstep_err != 2'b01);
    wire       dbg_active;                 // debug module is using the hart (assigned below)
    // safety_evt bit assignment: docs/html/integration/soc_resource_map.html.
    // [0] lockstep, [1] memory UE, [6:2] other lanes (bus parity, XIP, safety WDT, secure,
    // I-cache: wired by the integration lane), [7] system integrity.
    wire [2:0] sys_evt      = {ext_req, test_mode_s, dbg_active};
    wire       sys_bad      = ext_req | test_mode_s | (dbg_active & dbg_is_err);
    // Sources of other lanes are tied 0 here; each lane connects its event when it is integrated:
    // [2] bus parity, [3] XIP, [4] watchdog safety request, [5] secure, [6] I-cache, [8] GPIO, [9] Timer.
    // [3] XIP: xip_qspi.xip_ierr_o, 1-cycle pulse, a flash line failed its CRC twice (HSR-XIP-03;
    //     only with FLASH_LINE_CRC = 1). 0 when FLASH_XIP = 0.
    // [6] I-cache: soc_icache.safety_o, 1-cycle pulse, unrepaired parity error / cache fault /
    //     refill error (HSR-XIP-02/03). 0 when ICACHE_BYTES = 0.
    // Pulses are latched sticky in soc_rstgen safety_flags (SAFETY_STAT).
    wire       xip_dmode, xip_inv, xip_ierr, ic_safety;
    wire       evt_xip    = xip_ierr;
    wire       evt_icache = ic_safety;
    wire       evt_buspar = 1'b0, evt_secure = 1'b0;
    // apb_wdt SAFETY=1 holds wdt_rst_o until it sees presetn low; that handshake needs the
    // asynchronous (WDT_ASYNC) path. SAFETY_WDT = 1 therefore requires SAFETY_WDT_ASYNC = 1.
    // synopsys translate_off
    initial if (SAFETY_WDT != 0 && SAFETY_WDT_ASYNC == 0)
        $error("magpie_m1b_soc_top: SAFETY_WDT = 1 requires SAFETY_WDT_ASYNC = 1");
    // synopsys translate_on
    wire       wdt_safety_req, wdt_rst_hold;
    wire [1:0] wdt_err;
    wire [4:0] wdt_cause;
    // With WDT_ASYNC (required for SAFETY_WDT) the rstgen sets flag [4] itself from the asynchronous request.
    wire       evt_wdt = 1'b0;
    wire       evt_gpio = 1'b0, evt_timer = 1'b0;
    // HSR-SYS-08 (R19): asynchronous watchdog requests for soc_rstgen (WDT_ASYNC); from the
    // upgraded apb_wdt once it is integrated (wdt_rst_o, safety_req_o, wdt_err_o).
    // Mapping for the safety watchdog (apb_wdt SAFETY=1, lane/periph-b 934b827), checked 2026-11-28:
    //   apb_wdt.wdt_por_n    <- por_rst_n (soc_rstgen.por_rst_n_o)
    //   wdt_arst_req_a       <- apb_wdt.wdt_rst_o        (flop held until presetn is seen low)
    //   wdt_safety_req_a     <- apb_wdt.safety_req_o     (also, synchronised, -> evt_wdt)
    //   wdt_err_a            <- (apb_wdt.wdt_err_o != 2'b01)   (dual rail on the WDT side)
    wire       wdt_arst_req_a   = (SAFETY_WDT != 0) ? wdt_rst_hold          : 1'b0;
    wire       wdt_safety_req_a = (SAFETY_WDT != 0) ? wdt_safety_req        : 1'b0;
    wire       wdt_err_a        = (SAFETY_WDT != 0) ? (wdt_err != 2'b01)    : 1'b0;
    wire [15:0] safety_evt  = {6'b000000, evt_timer, evt_gpio,
                               sys_bad, evt_icache, evt_secure, evt_wdt, evt_xip, evt_buspar, mem_ue, lockstep_bad};
    wire       react_rst    = |(safety_evt & safety_evt_en);
    wire       react_nmi    = (SAFETY_NMI != 0) & (|(safety_evt & safety_nmi_en));
    reg        safety_nmi_q;               // registered like the other interrupt lines
    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) safety_nmi_q <= 1'b0; else safety_nmi_q <= react_nmi;
    assign rst_cause = rst_cause_full[2:0];
    // Preserve a watchdog pulse until an active SBA bus transaction drains.
    reg wdt_pending;
    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) wdt_pending <= 1'b0;
        else wdt_pending <= (wdt_pending || wdt_rst) && sb_busy;
    end
    soc_rstgen #(.WDT_ASYNC(SAFETY_WDT_ASYNC)) u_rstgen (
        .wdt_arst_req_a_i(wdt_arst_req_a), .wdt_safety_req_a_i(wdt_safety_req_a), .wdt_err_a_i(wdt_err_a),
        .clk(clk), .por_n(por_n), .wdt_req((wdt_rst || wdt_pending) && !sb_busy), .dbg_req(ndmreset && !sb_busy),
        .safety_req(react_rst && major_rst_en), .safety_evt(safety_evt), .sys_evt(sys_evt),
        .cause_clr(rst_cause_clr), .safety_clr(safety_flags_clr), .sys_clr(sys_flags_clr),
        .sys_rst_n(sys_rst_n), .por_rst_n_o(por_rst_n),
        .rst_cause(rst_cause_full), .safety_flags(safety_flags), .sys_flags(sys_flags),
        .safety_err_o(safety_err_o)
    );

    // ------------------------------------------------------------------ core
    wire        ibus_req, ibus_ready, ibus_gnt, dbus_req, dbus_we, dbus_ready;
    // CPU bus protocol: req / gnt / in-order response on both buses. With the fast path,
    // sync-read memories and an unregistered fetch address both buses run pipelined into the fast
    // path (FETCH_PIPE / DATA_PIPE); otherwise ibus_pipe2legacy / dbus_pipe2legacy at the CPU
    // turn them into the legacy held request (fast path LAT0 / FETCH_REG or the AXI bridge).
    localparam BUS_PIPE = (MEM_FASTPATH != 0) && (MEM_READ_LATENCY != 0) && (FASTPATH_FETCH_REG == 0);
    wire [31:0] ibus_addr, ibus_rdata, dbus_addr, dbus_wdata, dbus_rdata;
    wire [3:0]  dbus_wstrb;
    wire        dbus_gnt;                  // fast-path data grant (DATA_PIPE, v2.0)
    // data request as seen by the AXI bridge (the CPU's, or the one latched by a pipelined adapter)
    wire [31:0] ax_dbus_addr, ax_dbus_wdata;
    wire        ax_dbus_we;
    wire [3:0]  ax_dbus_wstrb;
    wire        ibus_err, dbus_err;        // error flag of the completing access (valid with *_ready)
    wire        mtip, msip, meip;          // from CLINT / PLIC (combinational)
    // Interrupt lines are registered before the core: the core has a combinational
    // path irq -> csr.irq_pending -> redirect_target -> i_mem_addr (phys line report);
    // a flop here cuts mtime>=mtimecmp compare and the PLIC priority encoder off that
    // path at the cost of one cycle of interrupt latency.
    reg         mtip_q, msip_q, meip_q;
    always @(posedge clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            mtip_q <= 1'b0; msip_q <= 1'b0; meip_q <= 1'b0;
        end else begin
            mtip_q <= mtip; msip_q <= msip; meip_q <= meip;
        end
    end
    wire        dm_halt_req, dm_resume_req, hart_halted, debug_mode;
    assign dbg_active = dm_halt_req | hart_halted | debug_mode | ndmreset;   // HSR-DBG-03
    wire        dm_acc_en, dm_acc_write, dm_acc_err;
    wire [15:0] dm_acc_regno;
    wire [31:0] dm_acc_wdata, dm_acc_rdata;
    wire [2:0]  dbg_state_unused;

    wire core_wfi, wfi_cg_en, cpu_clk;
    wire        bp_pred_taken;
    wire [31:0] bp_pred_target;
    wire        bp_pred_slot, bp_pred_len32;
    assign cpu_clk_en = !(core_wfi && wfi_cg_en);
    soc_icg u_cpu_icg (.clk_i(clk), .en_i(cpu_clk_en), .clk_o(cpu_clk));

    // CPU pins (pipelined buses; declared here so the lockstep checker can observe them)
    wire p_ibus_req, p_ibus_gnt, p_ibus_ready;
    wire [31:0] p_ibus_addr;
    wire [32*(1+FETCH64)-1:0] p_ibus_rdata;
    wire [FETCH64:0] p_ibus_err;
    wire word_req, word_ready, word_gnt, word_err;
    wire [31:0] word_addr, word_rdata, rom_hi, ram_hi;
    // The synchronous behavioral model supplies two words per local read.
    // ECC and legacy controllers keep the original 32-bit transaction size.
    localparam WIDE_MEM = FETCH64 != 0 && BUS_PIPE && MEM_ECC == 0;
    generate if (FETCH64 != 0) begin : g_if64
        if (BUS_ERR_EN == 0 || ROM_WORDS < 2 || SRAM_WORDS < 2)
            initial $fatal(1,"FETCH64 needs BUS_ERR_EN=1 and >=8-byte memories");
        soc_ifetch64 #(.NATIVE(WIDE_MEM), .FLASH_XIP(FLASH_XIP),
            .ROM_MASK(ROM_MASK), .SRAM_MASK(SRAM_MASK)) bridge (
            .clk(cpu_clk), .resetn(sys_rst_n),
            .req(p_ibus_req), .addr(p_ibus_addr), .gnt(p_ibus_gnt),
            .valid(p_ibus_ready), .data(p_ibus_rdata), .err(p_ibus_err),
            .bus_req(word_req), .bus_addr(word_addr), .bus_gnt(word_gnt),
            .bus_valid(word_ready), .bus_data(word_rdata), .bus_err(word_err),
            .rom_hi(rom_hi), .ram_hi(ram_hi));
    end else begin : g_if32
        assign word_req = p_ibus_req;
        assign word_addr = p_ibus_addr;
        assign p_ibus_gnt = word_gnt;
        assign p_ibus_ready = word_ready;
        assign p_ibus_rdata = word_rdata;
        assign p_ibus_err = word_err;
    end endgenerate
    wire        p_dbus_req, p_dbus_we, p_dbus_gnt, p_dbus_ready, p_dbus_err;
    wire [31:0] p_dbus_addr, p_dbus_wdata, p_dbus_rdata;
    wire [3:0]  p_dbus_wstrb;

    wire [300:0] retire;
    wire raw_req, raw_we, raw_gnt;
    wire [31:0] raw_addr, raw_wdata;
    wire [3:0] raw_wstrb;

    cpu_m1b_top #(
        .ISSUE_WIDTH(ISSUE_WIDTH), .FETCH64(FETCH64), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
        .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
        .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE), .DBG_PARALLEL(DBG_PARALLEL),
        .INSTRET_FAST(INSTRET_FAST), .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
         .RESET_PC(RESET_PC), .RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY),
               .NMI_EN(SAFETY_NMI), .BUS_ERR_EN(BUS_ERR_EN)) u_cpu (
        .clk(cpu_clk), .resetn(sys_rst_n), .reset_pc(RESET_PC), .trap(trap), .core_wfi(core_wfi),
        .ibus_req(p_ibus_req), .ibus_addr(p_ibus_addr), .ibus_gnt(p_ibus_gnt), .ibus_ready(p_ibus_ready),
        .ibus_rdata(p_ibus_rdata), .ibus_err(p_ibus_err),
        .retire_o(retire), .dbus_req(raw_req), .dbus_addr(raw_addr), .dbus_we(raw_we), .dbus_wstrb(raw_wstrb),
        .dbus_wdata(raw_wdata), .dbus_gnt(raw_gnt), .dbus_ready(p_dbus_ready), .dbus_rdata(p_dbus_rdata),
        .dbus_err(p_dbus_err),
        .irq_external_pulse(1'b0), .mtip(mtip_q), .msip(msip_q), .meip(meip_q), .nmi_i(safety_nmi_q),
        .dm_halt_req(dm_halt_req), .dm_resume_req(dm_resume_req),
        .dm_hart_halted(hart_halted), .debug_mode(debug_mode),
        .dm_acc_en(dm_acc_en), .dm_acc_write(dm_acc_write), .dm_acc_regno(dm_acc_regno),
        .dm_acc_wdata(dm_acc_wdata), .dm_acc_rdata(dm_acc_rdata), .dm_acc_err(dm_acc_err),
        .dbg_pc(dbg_pc), .dbg_instr(dbg_instr), .dbg_state(dbg_state_unused),
        .bp_pred_taken_o(bp_pred_taken), .bp_pred_target_o(bp_pred_target),
        .bp_pred_slot_o(bp_pred_slot), .bp_pred_len32_o(bp_pred_len32),
        .bp_ext_taken_i(1'b0), .bp_ext_target_i(32'h0), .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0)
    );
    generate if (BUS_PIPE) begin : g_bus_pipe
        assign ibus_req = word_req;   assign ibus_addr = word_addr;  assign word_gnt = ibus_gnt;
        assign word_ready = ibus_ready; assign word_rdata = ibus_rdata; assign word_err = ibus_err;
        assign dbus_req = p_dbus_req;   assign dbus_addr = p_dbus_addr;  assign dbus_we = p_dbus_we;
        assign dbus_wstrb = p_dbus_wstrb; assign dbus_wdata = p_dbus_wdata; assign p_dbus_gnt = dbus_gnt;
        assign p_dbus_ready = dbus_ready; assign p_dbus_rdata = dbus_rdata; assign p_dbus_err = dbus_err;
    end else begin : g_bus_adapt
        // legacy held request towards the fast path (LAT0 / FETCH_REG) or the AXI bridge
        ibus_pipe2legacy u_iadapt (
            .clk(cpu_clk), .rst_n(sys_rst_n),
            .m_req(word_req), .m_addr(word_addr), .m_gnt(word_gnt),
            .m_rvalid(word_ready), .m_rdata(word_rdata), .m_err(word_err),
            .s_req(ibus_req), .s_addr(ibus_addr), .s_ready(ibus_ready), .s_rdata(ibus_rdata), .s_err(ibus_err));
        dbus_pipe2legacy u_dadapt (
            .clk(cpu_clk), .rst_n(sys_rst_n),
            .m_req(p_dbus_req), .m_addr(p_dbus_addr), .m_we(p_dbus_we), .m_be(p_dbus_wstrb),
            .m_wdata(p_dbus_wdata), .m_gnt(p_dbus_gnt),
            .m_rvalid(p_dbus_ready), .m_rdata(p_dbus_rdata), .m_err(p_dbus_err),
            .s_req(dbus_req), .s_addr(dbus_addr), .s_we(dbus_we), .s_wstrb(dbus_wstrb), .s_wdata(dbus_wdata),
            .s_ready(dbus_ready), .s_rdata(dbus_rdata), .s_err(dbus_err));
    end endgenerate

    // ---------------------------------------------------------------- lockstep
    // Only checked data transactions reach either downstream adapter.
    generate
    if (LOCKSTEP != 0) begin : g_lockstep
        // Delay the grant seen by both cores until the protected transfer.
        wire shadow_clk, shadow_clk_en;
        wire lockstep_err_pulse_unused;
        soc_icg u_shadow_icg (.clk_i(clk), .en_i(shadow_clk_en), .clk_o(shadow_clk));
        cpu_m1b_lockstep #(
            .ISSUE_WIDTH(ISSUE_WIDTH), .FETCH64(FETCH64), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
            .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
            .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE), .DBG_PARALLEL(DBG_PARALLEL),
            .INSTRET_FAST(INSTRET_FAST), .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
            .RESET_PC(RESET_PC), .RV32A(RV32A), .PMP_ENTRIES(PMP_ENTRIES), .PMP_GRANULARITY(PMP_GRANULARITY),
            .NMI_EN(SAFETY_NMI), .BUS_ERR_EN(BUS_ERR_EN),
            .OFFSET(LOCKSTEP_OFFSET), .SHADOW_BP(LOCKSTEP_SHADOW_BP)
        ) u_lockstep (
            .clk_i(clk), .shadow_clk_i(shadow_clk), .shadow_clk_en_o(shadow_clk_en),
            .resetn_i(sys_rst_n), .reset_pc_i(RESET_PC), .main_clk_en_i(cpu_clk_en),
            .ibus_gnt_i(p_ibus_gnt), .ibus_ready_i(p_ibus_ready), .ibus_rdata_i(p_ibus_rdata), .ibus_err_i(p_ibus_err),
            .dbus_gnt_i(raw_gnt), .dbus_ready_i(p_dbus_ready), .dbus_rdata_i(p_dbus_rdata), .dbus_err_i(p_dbus_err),
            .irq_external_pulse_i(1'b0), .mtip_i(mtip_q), .msip_i(msip_q), .meip_i(meip_q),
            .nmi_i(safety_nmi_q),
            .dm_halt_req_i(dm_halt_req), .dm_resume_req_i(dm_resume_req),
            .dm_acc_en_i(dm_acc_en), .dm_acc_write_i(dm_acc_write),
            .dm_acc_regno_i(dm_acc_regno), .dm_acc_wdata_i(dm_acc_wdata),
            .bp_pred_taken_i(bp_pred_taken), .bp_pred_target_i(bp_pred_target),
            .bp_pred_slot_i(bp_pred_slot), .bp_pred_len32_i(bp_pred_len32),
            .trap_i(trap), .core_wfi_i(core_wfi),
            .ibus_req_i(p_ibus_req), .ibus_addr_i(p_ibus_addr),
            .retire_i(retire), .bus_gnt_i(p_dbus_gnt), .cpu_gnt_o(raw_gnt),
            .bus_req_o(p_dbus_req), .bus_addr_o(p_dbus_addr), .bus_we_o(p_dbus_we),
            .bus_wstrb_o(p_dbus_wstrb), .bus_wdata_o(p_dbus_wdata),
            .dbus_req_i(raw_req), .dbus_addr_i(raw_addr), .dbus_we_i(raw_we),
            .dbus_wstrb_i(raw_wstrb), .dbus_wdata_i(raw_wdata),
            .dm_hart_halted_i(hart_halted), .debug_mode_i(debug_mode),
            .dm_acc_rdata_i(dm_acc_rdata), .dm_acc_err_i(dm_acc_err),
            .dbg_pc_i(dbg_pc), .dbg_instr_i(dbg_instr), .dbg_state_i(dbg_state_unused),
            .test_mode_i(test_mode_s), .selftest_i(lockstep_selftest), .err_clr_i(lockstep_err_clr),
            .cmp_en_o(lockstep_cmp_en), .err_o(lockstep_err),
            .err_pulse_o(lockstep_err_pulse_unused)
        );
    end else begin : g_single
        assign p_dbus_req = raw_req;
        assign p_dbus_addr = raw_addr;
        assign p_dbus_we = raw_we;
        assign p_dbus_wstrb = raw_wstrb;
        assign p_dbus_wdata = raw_wdata;
        assign raw_gnt = p_dbus_gnt;
        assign lockstep_err    = 2'b01;
        assign lockstep_cmp_en = 1'b0;
    end
    endgenerate

    // ------------------------------------------------------------------ debug
    wire [31:0] sb_awaddr, sb_araddr, sb_wdata, sb_rdata;
    wire [3:0] sb_wstrb;
    wire [1:0] sb_bresp, sb_rresp;
    wire sb_awvalid, sb_awready, sb_wvalid, sb_wready, sb_bvalid, sb_bready;
    wire sb_arvalid, sb_arready, sb_rvalid, sb_rready;
    wire [63:0] dmi_reads_unused, dmi_writes_unused;
    dtm u_dtm (
        .clk(clk), .rst(!por_rst_n), .sys_rst_n(sys_rst_n),
        .tck(tck), .tms(tms), .tdi(tdi), .tdo(tdo),
        .halt_req(dm_halt_req), .resume_req(dm_resume_req), .ndmreset(ndmreset),
        .hart_halted(hart_halted), .hart_havereset(1'b0),
        .acc_en(dm_acc_en), .acc_write(dm_acc_write), .acc_regno(dm_acc_regno),
        .acc_wdata(dm_acc_wdata), .acc_rdata(dm_acc_rdata), .acc_err(dm_acc_err),
        .sba_awaddr(sb_awaddr), .sba_awvalid(sb_awvalid), .sba_awready(sb_awready),
        .sba_wdata(sb_wdata), .sba_wstrb(sb_wstrb), .sba_wvalid(sb_wvalid), .sba_wready(sb_wready),
        .sba_bresp(sb_bresp), .sba_bvalid(sb_bvalid), .sba_bready(sb_bready),
        .sba_araddr(sb_araddr), .sba_arvalid(sb_arvalid), .sba_arready(sb_arready),
        .sba_rdata(sb_rdata), .sba_rresp(sb_rresp), .sba_rvalid(sb_rvalid), .sba_rready(sb_rready),
        .sba_busy(sb_busy),
        .dmi_reads(dmi_reads_unused), .dmi_writes(dmi_writes_unused)
    );

    // ------------------------------------------------- native -> AXI4-Lite
    wire        i_arvalid, i_arready, i_rvalid, i_rready;
    wire [31:0] i_araddr, i_rdata;
    wire [2:0]  i_arprot;
    wire [1:0]  i_rresp;
    wire        d_arvalid, d_arready, d_rvalid, d_rready;
    wire        d_awvalid, d_awready, d_wvalid, d_wready, d_bvalid, d_bready;
    wire [31:0] d_araddr, d_rdata, d_awaddr, d_wdata;
    wire [2:0]  d_arprot, d_awprot;
    wire [1:0]  d_rresp, d_bresp;
    wire [3:0]  d_wstrb;
    wire        axi_err_unused;

    // native bus as seen by the AXI bridge (= the CPU bus unless MEM_FASTPATH takes ROM / SRAM)
    wire        ax_ibus_req, ax_ibus_ready, ax_dbus_req, ax_dbus_ready, ax_ibus_err, ax_dbus_err;
    wire [31:0] ax_ibus_rdata, ax_dbus_rdata;
    wire [31:0] ax_ibus_addr;      // = ibus_addr, or the address latched for a pipelined fetch

    // ---------------------------------------------- XIP instruction cache (ICACHE_BYTES != 0)
    // Fetch slow path (ax_ibus_*) -> soc_icache -> axil_bridge (uncached fetches, br_ibus_*);
    // the bridge's AXI4-Lite fetch master (bl_*) is merged with the cache's line refill
    // (INCR8, ARPROT[2] = 1) onto xbar m0 (i_*, arlen from the cache). ICACHE_BYTES = 0: all
    // pass-through, i_arlen = 0 (the v1.4 fetch path).
    wire        br_ibus_req, br_ibus_ready, br_ibus_err;
    wire [31:0] br_ibus_rdata;
    wire        bl_arvalid, bl_arready, bl_rvalid, bl_rready;
    wire [31:0] bl_araddr, bl_rdata;
    wire [2:0]  bl_arprot;
    wire [1:0]  bl_rresp;
    wire [7:0]  i_arlen;
    wire        i_rlast;
    generate if (ICACHE_BYTES != 0) begin : g_icache
        wire ic_busy, ic_miss, ic_perr, ic_late, ic_fault, ic_rerr, ic_irq, ic_ack;
        soc_icache #(
            .XIP_BASE(32'h3000_0000), .XIP_MASK(32'hFF00_0000), .XIP_AW(24),
            .BYTES(ICACHE_BYTES), .DIRECT(0), .PARITY(1), .NEXT_LINE(1)
        ) u_icache (
            .clk(clk), .rst_n(sys_rst_n),
            .en_i(1'b1), .inv_i(1'b0), .clr_i(1'b0),
            .xip_dmode_i(xip_dmode), .xip_inv_i(xip_inv),
            .busy_o(ic_busy), .ev_miss_o(ic_miss), .ev_perr_o(ic_perr), .err_late_o(ic_late),
            .fault_o(ic_fault), .rerr_o(ic_rerr), .safety_o(ic_safety), .irq_o(ic_irq),
            .c_req(ax_ibus_req), .c_addr(ax_ibus_addr), .c_ready(ax_ibus_ready), .c_rdata(ax_ibus_rdata),
            .c_ack(ic_ack),                // DIRECT = 0: always 0 (no SYNC_ACK in this core)
            .p_req(br_ibus_req), .p_ready(br_ibus_ready), .p_rdata(br_ibus_rdata),
            .l_arvalid(bl_arvalid), .l_arready(bl_arready), .l_araddr(bl_araddr), .l_arprot(bl_arprot),
            .l_rvalid(bl_rvalid), .l_rready(bl_rready), .l_rdata(bl_rdata), .l_rresp(bl_rresp),
            .m_arvalid(i_arvalid), .m_arready(i_arready), .m_araddr(i_araddr), .m_arlen(i_arlen),
            .m_arprot(i_arprot), .m_rvalid(i_rvalid), .m_rready(i_rready), .m_rdata(i_rdata),
            .m_rresp(i_rresp), .m_rlast(i_rlast)
        );
        // Bridge error only accompanies a bridge (uncached) response; a refill error is
        // reported through safety_o (evt_icache) and the bus-error monitor, the core gets 0.
        assign ax_ibus_err = br_ibus_err;
    end else begin : g_noicache
        assign ic_safety     = 1'b0;
        assign i_arlen       = 8'd0;
        assign br_ibus_req   = ax_ibus_req;
        assign ax_ibus_ready = br_ibus_ready;
        assign ax_ibus_rdata = br_ibus_rdata;
        assign ax_ibus_err   = br_ibus_err;
        assign i_arvalid     = bl_arvalid;
        assign bl_arready    = i_arready;
        assign i_araddr      = bl_araddr;
        assign i_arprot      = bl_arprot;
        assign bl_rvalid     = i_rvalid;
        assign i_rready      = bl_rready;
        assign bl_rdata      = i_rdata;
        assign bl_rresp      = i_rresp;
    end endgenerate

    axil_bridge u_axil (
        .clk(clk), .resetn(sys_rst_n),
        .ibus_req(br_ibus_req), .ibus_addr(ax_ibus_addr), .ibus_ready(br_ibus_ready), .ibus_rdata(br_ibus_rdata),
        .dbus_req(ax_dbus_req), .dbus_addr(ax_dbus_addr), .dbus_we(ax_dbus_we), .dbus_wstrb(ax_dbus_wstrb),
        .dbus_wdata(ax_dbus_wdata), .dbus_ready(ax_dbus_ready), .dbus_rdata(ax_dbus_rdata),
        .m_axi_i_arvalid(bl_arvalid), .m_axi_i_arready(bl_arready), .m_axi_i_araddr(bl_araddr),
        .m_axi_i_arprot(bl_arprot), .m_axi_i_rvalid(bl_rvalid), .m_axi_i_rready(bl_rready),
        .m_axi_i_rdata(bl_rdata), .m_axi_i_rresp(bl_rresp),
        .m_axi_d_arvalid(d_arvalid), .m_axi_d_arready(d_arready), .m_axi_d_araddr(d_araddr),
        .m_axi_d_arprot(d_arprot), .m_axi_d_rvalid(d_rvalid), .m_axi_d_rready(d_rready),
        .m_axi_d_rdata(d_rdata), .m_axi_d_rresp(d_rresp),
        .m_axi_d_awvalid(d_awvalid), .m_axi_d_awready(d_awready), .m_axi_d_awaddr(d_awaddr),
        .m_axi_d_awprot(d_awprot), .m_axi_d_wvalid(d_wvalid), .m_axi_d_wready(d_wready),
        .m_axi_d_wdata(d_wdata), .m_axi_d_wstrb(d_wstrb),
        .m_axi_d_bvalid(d_bvalid), .m_axi_d_bready(d_bready), .m_axi_d_bresp(d_bresp),
        .dbg_axi_err(axi_err_unused), .ibus_err(br_ibus_err), .dbus_err(ax_dbus_err)
    );

    // ------------------------------------------------------------- crossbar
    // master side (packed m2 = SBA, m1 = D, m0 = I). AXI4 tie-offs for AXI4-Lite masters.
    wire [NM-1:0]      x_awready, x_wready, x_bvalid, x_arready, x_rvalid, x_rlast;
    wire [NM*IDW-1:0]  x_bid, x_rid;
    wire [NM*2-1:0]    x_bresp, x_rresp;
    wire [NM*32-1:0]   x_rdata;

    assign i_arready = x_arready[0];
    assign i_rvalid  = x_rvalid[0];
    assign i_rdata   = x_rdata[31:0];
    assign i_rresp   = x_rresp[1:0];
    assign i_rlast   = x_rlast[0];
    assign d_arready = x_arready[1];
    assign d_rvalid  = x_rvalid[1];
    assign d_rdata   = x_rdata[63:32];
    assign d_rresp   = x_rresp[3:2];
    assign d_awready = x_awready[1];
    assign d_wready  = x_wready[1];
    assign d_bvalid  = x_bvalid[1];
    assign d_bresp   = x_bresp[3:2];

    // Once admitted, hold each SBA address channel until accepted. CPU
    // requests win when a new SBA request competes for the same channel.
    reg sb_ar_admitted, sb_wr_admitted, sb_aw_accepted, sb_w_accepted;
    wire cpu_bus_request = i_arvalid || d_arvalid || d_awvalid || d_wvalid;
    wire sb_ar_allow = sb_ar_admitted || !cpu_bus_request;
    wire sb_wr_allow = sb_wr_admitted || !cpu_bus_request;
    always @(posedge clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            sb_ar_admitted <= 0; sb_wr_admitted <= 0;
            sb_aw_accepted <= 0; sb_w_accepted <= 0;
        end else begin
            if (sb_arvalid && sb_ar_allow)
                sb_ar_admitted <= !x_arready[2];
            if ((sb_awvalid || sb_wvalid) && sb_wr_allow) begin
                sb_wr_admitted <= 1;
                if (sb_awvalid && x_awready[2]) sb_aw_accepted <= 1;
                if (sb_wvalid && x_wready[2]) sb_w_accepted <= 1;
                if ((sb_aw_accepted || (sb_awvalid && x_awready[2])) &&
                    (sb_w_accepted || (sb_wvalid && x_wready[2]))) begin
                    sb_wr_admitted <= 0; sb_aw_accepted <= 0; sb_w_accepted <= 0;
                end
            end
        end
    end

    assign sb_awready = x_awready[2] && sb_wr_allow;
    assign sb_wready = x_wready[2] && sb_wr_allow;
    assign sb_bvalid = x_bvalid[2];
    assign sb_bresp = x_bresp[5:4];
    assign sb_arready = x_arready[2] && sb_ar_allow;
    assign sb_rvalid = x_rvalid[2];
    assign sb_rdata = x_rdata[95:64];
    assign sb_rresp = x_rresp[5:4];

    // slave side
    wire [NS*SIDW-1:0] s_awid, s_bid, s_arid, s_rid;
    wire [NS*32-1:0]   s_awaddr, s_araddr, s_wdata, s_rdata;
    wire [NS*8-1:0]    s_awlen, s_arlen;
    wire [NS*3-1:0]    s_awsize, s_arsize, s_awprot, s_arprot;
    wire [NS*2-1:0]    s_awburst, s_arburst, s_bresp, s_rresp;
    wire [NS-1:0]      s_awlock, s_arlock;
    wire [NS*4-1:0]    s_awcache, s_arcache, s_wstrb;
    wire [NS-1:0]      s_awvalid, s_awready, s_wlast, s_wvalid, s_wready;
    wire [NS-1:0]      s_bvalid, s_bready, s_arvalid, s_arready, s_rlast, s_rvalid, s_rready;

    axi_xbar #(
        .NM(NM), .NS(NS), .IDW(IDW),
        .S_BASE(XB_BASE), .S_MASK(XB_MASK), .CONN(XB_CONN)
    ) u_xbar (
        .clk(clk), .rst_n(sys_rst_n),
        .s_axi_awid    ({3*IDW{1'b0}}),
        .s_axi_awaddr  ({ sb_awaddr, d_awaddr, 32'h0 }),
        .s_axi_awlen   ({ 8'd0, 8'd0, 8'd0 }),
        .s_axi_awsize  ({ 3'd2, 3'd2, 3'd2 }),
        .s_axi_awburst ({ 2'b01, 2'b01, 2'b01 }),
        .s_axi_awlock  ( 3'b000 ),
        .s_axi_awcache ({ 4'b0010, 4'b0010, 4'b0010 }),
        .s_axi_awprot  ({ 3'b000, d_awprot, 3'b000 }),
        .s_axi_awvalid ({ sb_awvalid && sb_wr_allow, d_awvalid, 1'b0 }),
        .s_axi_awready ( x_awready ),
        .s_axi_wdata   ({ sb_wdata, d_wdata, 32'h0 }),
        .s_axi_wstrb   ({ sb_wstrb, d_wstrb, 4'h0 }),
        .s_axi_wlast   ( 3'b111 ),
        .s_axi_wvalid  ({ sb_wvalid && sb_wr_allow, d_wvalid, 1'b0 }),
        .s_axi_wready  ( x_wready ),
        .s_axi_bid     ( x_bid ),
        .s_axi_bresp   ( x_bresp ),
        .s_axi_bvalid  ( x_bvalid ),
        .s_axi_bready  ({ sb_bready, d_bready, 1'b1 }),
        .s_axi_arid    ({3*IDW{1'b0}}),
        .s_axi_araddr  ({ sb_araddr, d_araddr, i_araddr }),
        .s_axi_arlen   ({ 8'd0, 8'd0, i_arlen }),
        .s_axi_arsize  ({ 3'd2, 3'd2, 3'd2 }),
        .s_axi_arburst ({ 2'b01, 2'b01, 2'b01 }),
        .s_axi_arlock  ( 3'b000 ),
        .s_axi_arcache ({ 4'b0010, 4'b0010, 4'b0010 }),
        .s_axi_arprot  ({ 3'b000, d_arprot, i_arprot }),
        .s_axi_arvalid ({ sb_arvalid && sb_ar_allow, d_arvalid, i_arvalid }),
        .s_axi_arready ( x_arready ),
        .s_axi_rid     ( x_rid ),
        .s_axi_rdata   ( x_rdata ),
        .s_axi_rresp   ( x_rresp ),
        .s_axi_rlast   ( x_rlast ),
        .s_axi_rvalid  ( x_rvalid ),
        .s_axi_rready  ({ sb_rready, d_rready, i_rready }),
        .m_axi_awid(s_awid), .m_axi_awaddr(s_awaddr), .m_axi_awlen(s_awlen), .m_axi_awsize(s_awsize),
        .m_axi_awburst(s_awburst), .m_axi_awlock(s_awlock), .m_axi_awcache(s_awcache),
        .m_axi_awprot(s_awprot), .m_axi_awvalid(s_awvalid), .m_axi_awready(s_awready),
        .m_axi_wdata(s_wdata), .m_axi_wstrb(s_wstrb), .m_axi_wlast(s_wlast),
        .m_axi_wvalid(s_wvalid), .m_axi_wready(s_wready),
        .m_axi_bid(s_bid), .m_axi_bresp(s_bresp), .m_axi_bvalid(s_bvalid), .m_axi_bready(s_bready),
        .m_axi_arid(s_arid), .m_axi_araddr(s_araddr), .m_axi_arlen(s_arlen), .m_axi_arsize(s_arsize),
        .m_axi_arburst(s_arburst), .m_axi_arlock(s_arlock), .m_axi_arcache(s_arcache),
        .m_axi_arprot(s_arprot), .m_axi_arvalid(s_arvalid), .m_axi_arready(s_arready),
        .m_axi_rid(s_rid), .m_axi_rdata(s_rdata), .m_axi_rresp(s_rresp), .m_axi_rlast(s_rlast),
        .m_axi_rvalid(s_rvalid), .m_axi_rready(s_rready)
    );

    // ---------------------------------------- s0..s3: AXI4 -> register bus
    wire [3:0]  r_en, r_err, r_busy, r_rhold, r_rerr;
    wire [31:0] r_addr  [0:3];
    wire [3:0]  r_wstrb [0:3];
    wire [31:0] r_wdata [0:3];
    wire [31:0] r_rdata [0:3];

    genvar gs;
    generate for (gs = 0; gs < 4; gs = gs + 1) begin : g_regslv
        axi4_to_reg #(.IDW(SIDW), .READ_LATENCY((gs < 2) ? MEM_READ_LATENCY : 0)) u_a2r (
            .clk(clk), .rst_n(sys_rst_n),
            .s_axi_awid(s_awid[gs*SIDW +: SIDW]), .s_axi_awaddr(s_awaddr[gs*32 +: 32]),
            .s_axi_awlen(s_awlen[gs*8 +: 8]), .s_axi_awsize(s_awsize[gs*3 +: 3]), .s_axi_awburst(s_awburst[gs*2 +: 2]),
            .s_axi_awvalid(s_awvalid[gs]), .s_axi_awready(s_awready[gs]),
            .s_axi_wdata(s_wdata[gs*32 +: 32]), .s_axi_wstrb(s_wstrb[gs*4 +: 4]),
            .s_axi_wlast(s_wlast[gs]), .s_axi_wvalid(s_wvalid[gs]), .s_axi_wready(s_wready[gs]),
            .s_axi_bid(s_bid[gs*SIDW +: SIDW]), .s_axi_bresp(s_bresp[gs*2 +: 2]),
            .s_axi_bvalid(s_bvalid[gs]), .s_axi_bready(s_bready[gs]),
            .s_axi_arid(s_arid[gs*SIDW +: SIDW]), .s_axi_araddr(s_araddr[gs*32 +: 32]),
            .s_axi_arlen(s_arlen[gs*8 +: 8]), .s_axi_arsize(s_arsize[gs*3 +: 3]), .s_axi_arburst(s_arburst[gs*2 +: 2]),
            .s_axi_arvalid(s_arvalid[gs]), .s_axi_arready(s_arready[gs]),
            .s_axi_rid(s_rid[gs*SIDW +: SIDW]), .s_axi_rdata(s_rdata[gs*32 +: 32]),
            .s_axi_rresp(s_rresp[gs*2 +: 2]), .s_axi_rlast(s_rlast[gs]),
            .s_axi_rvalid(s_rvalid[gs]), .s_axi_rready(s_rready[gs]),
            .reg_en(r_en[gs]), .reg_addr(r_addr[gs]), .reg_wstrb(r_wstrb[gs]),
            .reg_wdata(r_wdata[gs]), .reg_rdata(r_rdata[gs]), .reg_err(r_err[gs]),
            .reg_busy(r_busy[gs]), .reg_rhold(r_rhold[gs]), .reg_rerr(r_rerr[gs])
        );
    end endgenerate

    // ---------------------------------------------- memory register bus ([0] ROM, [1] SRAM)
    wire [1:0]  mm_en, mm_err, mm_busy, mm_rhold, mm_rerr;
    wire [63:0] mm_addr, mm_wdata, mm_rdata;
    wire [7:0]  mm_wstrb;
    generate if (MEM_FASTPATH != 0) begin : g_fast
        wire [1:0] fx_err, fx_busy, fx_rhold, fx_rerr;
        wire [63:0] fx_rdata;
        soc_mem_fastpath #(
            .ROM_MASK(ROM_MASK), .SRAM_MASK(SRAM_MASK),
            .READ_LATENCY(MEM_READ_LATENCY), .FETCH_REG(FASTPATH_FETCH_REG),
            .FETCH_PIPE(BUS_PIPE), .PIPE_B2B(MEM_ECC == 0), .DATA_PIPE(BUS_PIPE)
        ) u_fastpath (
            .clk(clk), .rst_n(sys_rst_n),
            .ibus_req(ibus_req), .ibus_addr(ibus_addr), .ibus_ready(ibus_ready), .ibus_rdata(ibus_rdata),
            .ibus_gnt(ibus_gnt),
            .dbus_req(dbus_req), .dbus_addr(dbus_addr), .dbus_we(dbus_we), .dbus_wstrb(dbus_wstrb),
            .dbus_wdata(dbus_wdata), .dbus_ready(dbus_ready), .dbus_rdata(dbus_rdata), .dbus_gnt(dbus_gnt),
            .ibus_err(ibus_err), .dbus_err(dbus_err),
            .s_ibus_req(ax_ibus_req), .s_ibus_addr(ax_ibus_addr), .s_ibus_ready(ax_ibus_ready), .s_ibus_rdata(ax_ibus_rdata), .s_ibus_err(ax_ibus_err),
            .s_dbus_req(ax_dbus_req), .s_dbus_addr(ax_dbus_addr), .s_dbus_we(ax_dbus_we),
            .s_dbus_wstrb(ax_dbus_wstrb), .s_dbus_wdata(ax_dbus_wdata), .s_dbus_ready(ax_dbus_ready), .s_dbus_rdata(ax_dbus_rdata), .s_dbus_err(ax_dbus_err),
            .x_en(r_en[1:0]), .x_addr({r_addr[1], r_addr[0]}), .x_wstrb({r_wstrb[1], r_wstrb[0]}),
            .x_wdata({r_wdata[1], r_wdata[0]}), .x_rdata(fx_rdata), .x_err(fx_err),
            .x_busy(fx_busy), .x_rhold(fx_rhold), .x_rerr(fx_rerr),
            .m_en(mm_en), .m_addr(mm_addr), .m_wstrb(mm_wstrb), .m_wdata(mm_wdata),
            .m_rdata(mm_rdata), .m_err(mm_err), .m_busy(mm_busy), .m_rhold(mm_rhold), .m_rerr(mm_rerr)
        );
        assign r_rdata[0]   = fx_rdata[31:0];
        assign r_rdata[1]   = fx_rdata[63:32];
        assign r_err[1:0]   = fx_err;
        assign r_busy[1:0]  = fx_busy;
        assign r_rhold[1:0] = fx_rhold;
        assign r_rerr[1:0]  = fx_rerr;
    end else begin : g_nofast
        assign ax_ibus_req  = ibus_req;
        assign ax_ibus_addr = ibus_addr;
        assign ibus_gnt     = ax_ibus_ready;
        assign ibus_ready   = ax_ibus_ready;
        assign ibus_rdata   = ax_ibus_rdata;
        assign ibus_err     = ax_ibus_err;
        assign ax_dbus_req  = dbus_req;
        assign ax_dbus_addr = dbus_addr;  assign ax_dbus_we = dbus_we;
        assign ax_dbus_wstrb = dbus_wstrb; assign ax_dbus_wdata = dbus_wdata;
        assign dbus_gnt     = dbus_ready;
        assign dbus_ready   = ax_dbus_ready;
        assign dbus_rdata   = ax_dbus_rdata;
        assign dbus_err     = ax_dbus_err;
        assign mm_en        = r_en[1:0];
        assign mm_addr      = {r_addr[1], r_addr[0]};
        assign mm_wstrb     = {r_wstrb[1], r_wstrb[0]};
        assign mm_wdata     = {r_wdata[1], r_wdata[0]};
        assign r_rdata[0]   = mm_rdata[31:0];
        assign r_rdata[1]   = mm_rdata[63:32];
        assign r_err[1:0]   = mm_err;
        assign r_busy[1:0]  = mm_busy;
        assign r_rhold[1:0] = mm_rhold;
        assign r_rerr[1:0]  = mm_rerr;
    end endgenerate

    // ROM / SRAM implementation, selected by MEM_READ_LATENCY:
    //   0 -> soc_mem      (behavioural, combinational read)      hierarchy g_bmem.u_rom / u_sram
    //   1 -> soc_mem_t28  (28 nm sync-read macros or models,      hierarchy g_tmem.u_rom / u_sram
    //                      4 x 8192x32 SRAM banks, 1 x 4096x32 ROM; ip/sys/soc_mem)
    generate if (MEM_READ_LATENCY == 0 || WIDE_MEM) begin : g_bmem
        soc_mem #(.SYNC_PAIR(WIDE_MEM), .WORDS(ROM_WORDS), .READ_ONLY(1), .INIT_HEX(ROM_HEX)) u_rom (
            .clk(clk), .en(mm_en[0]), .addr(mm_addr[31:0]), .wstrb(mm_wstrb[3:0]), .wdata(mm_wdata[31:0]),
            .rdata_hi(rom_hi), .rdata(mm_rdata[31:0]), .err(mm_err[0])
        );
        soc_mem #(.SYNC_PAIR(WIDE_MEM), .WORDS(SRAM_WORDS), .READ_ONLY(0), .INIT_HEX(SRAM_HEX)) u_sram (
            .clk(clk), .en(mm_en[1]), .addr(mm_addr[63:32]), .wstrb(mm_wstrb[7:4]), .wdata(mm_wdata[63:32]),
            .rdata_hi(ram_hi), .rdata(mm_rdata[63:32]), .err(mm_err[1])
        );
    end else if (MEM_ECC == 0) begin : g_tmem
        soc_mem_t28 #(.WORDS(ROM_WORDS), .BANK_WORDS(ROM_WORDS), .READ_ONLY(1), .INIT_HEX(ROM_HEX)) u_rom (
            .clk(clk), .en(mm_en[0]), .addr(mm_addr[31:0]), .wstrb(mm_wstrb[3:0]), .wdata(mm_wdata[31:0]),
            .rdata(mm_rdata[31:0]), .err(mm_err[0])
        );
        soc_mem_t28 #(.WORDS(SRAM_WORDS), .BANK_WORDS(8192), .READ_ONLY(0), .INIT_HEX(SRAM_HEX)) u_sram (
            .clk(clk), .en(mm_en[1]), .addr(mm_addr[63:32]), .wstrb(mm_wstrb[7:4]), .wdata(mm_wdata[63:32]),
            .rdata(mm_rdata[63:32]), .err(mm_err[1])
        );
    end else begin : g_tmem
        // same hierarchy names as the non-ECC build: g_tmem.u_rom / g_tmem.u_sram
        wire        rom_ce, rom_ue, ram_ce, ram_ue;
        wire [31:0] rom_eaddr, ram_eaddr;
        wire rom_scrub_pass_unused;
        soc_mem_ecc #(.WORDS(ROM_WORDS), .BANK_WORDS(ROM_WORDS), .READ_ONLY(1), .INIT_HEX(ROM_HEX), .SCRUB(MEM_SCRUB)) u_rom (
            .clk(clk), .rst_n(sys_rst_n), .en(mm_en[0]), .addr(mm_addr[31:0]), .wstrb(mm_wstrb[3:0]), .wdata(mm_wdata[31:0]),
            .rdata(mm_rdata[31:0]), .err(mm_err[0]), .busy(mm_busy[0]), .rhold(mm_rhold[0]), .rerr(mm_rerr[0]),
            .inject_i(2'b00), .ecc_ce_o(rom_ce), .ecc_ue_o(rom_ue), .ecc_addr_o(rom_eaddr),
            .scrub_en_i(scrub_en), .scrub_exp_i(scrub_exp), .scrub_pass_o(rom_scrub_pass_unused)
        );
        soc_mem_ecc #(.WORDS(SRAM_WORDS), .BANK_WORDS(8192), .READ_ONLY(0), .INIT_HEX(SRAM_HEX), .SCRUB(MEM_SCRUB)) u_sram (
            .clk(clk), .rst_n(sys_rst_n), .en(mm_en[1]), .addr(mm_addr[63:32]), .wstrb(mm_wstrb[7:4]), .wdata(mm_wdata[63:32]),
            .rdata(mm_rdata[63:32]), .err(mm_err[1]), .busy(mm_busy[1]), .rhold(mm_rhold[1]), .rerr(mm_rerr[1]),
            .inject_i(ecc_inject), .ecc_ce_o(ram_ce), .ecc_ue_o(ram_ue), .ecc_addr_o(ram_eaddr),
            .scrub_en_i(scrub_en), .scrub_exp_i(scrub_exp), .scrub_pass_o(scrub_pass)
        );
        assign mem_ce       = rom_ce | ram_ce;
        assign mem_ue       = rom_ue | ram_ue;
        assign mem_err_sram = ram_ce | ram_ue;
        assign mem_err_addr = (ram_ce | ram_ue) ? ram_eaddr : rom_eaddr;
    end endgenerate
    generate if (MEM_READ_LATENCY == 0 || MEM_ECC == 0) begin : g_noecc
        assign mm_busy = 2'b00;
        assign mm_rhold = 2'b00;
        assign mm_rerr = 2'b00;
        assign mem_ce = 1'b0;
        assign mem_ue = 1'b0;
        assign mem_err_sram = 1'b0;
        assign mem_err_addr = 32'h0;
        assign scrub_pass   = 1'b0;
    end endgenerate
    assign r_busy[3:2]  = 2'b00;
    assign r_rhold[3:2] = 2'b00;
    assign r_rerr[3:2]  = 2'b00;
    // synthesis translate_off
    initial if (MEM_ECC != 0 && MEM_READ_LATENCY == 0) $fatal(1, "magpie_m1b_soc_top: MEM_ECC needs MEM_READ_LATENCY=1");
    // synthesis translate_on
    clint u_clint (
        .clk(clk), .resetn(sys_rst_n), .en(r_en[2]), .addr(r_addr[2]), .wstrb(r_wstrb[2]),
        .wdata(r_wdata[2]), .rdata(r_rdata[2]), .mtip(mtip), .msip(msip)
    );
    assign r_err[2] = 1'b0;

    wire [15:1] irq_src;   // PLIC source id = bit index
    soc_plic #(.NSRC(15)) u_plic (
        .clk(clk), .rst_n(sys_rst_n), .src(irq_src), .en(r_en[3]), .addr(r_addr[3]),
        .wdata(r_wdata[3]), .wstrb(r_wstrb[3]), .rdata(r_rdata[3]), .meip_o(meip)
    );
    assign r_err[3] = 1'b0;

    // ------------------------------------------- bus-error monitor (to SYSCTL)
    // Address of the in-flight access per channel (core is single outstanding
    // per channel), latched at the address handshake; an error response then
    // reports that address.
    reg [31:0] i_addr_q, d_raddr_q, d_waddr_q;
    always @(posedge clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            i_addr_q <= 32'h0; d_raddr_q <= 32'h0; d_waddr_q <= 32'h0;
        end else begin
            if (i_arvalid && i_arready) i_addr_q  <= i_araddr;
            if (d_arvalid && d_arready) d_raddr_q <= d_araddr;
            if (d_awvalid && d_awready) d_waddr_q <= d_awaddr;
        end
    end
    wire ierr = i_rvalid && i_rready && i_rresp[1];
    wire rerr = d_rvalid && d_rready && d_rresp[1];
    wire berr = d_bvalid && d_bready && d_bresp[1];
    // Simultaneous errors: retain write, then data read, then fetch.
    wire        berr_evt   = ierr | rerr | berr;
    wire        berr_multi = (ierr & rerr) | (ierr & berr) | (rerr & berr);
    wire [31:0] berr_addr  = berr ? d_waddr_q : rerr ? d_raddr_q : i_addr_q;
    wire [1:0]  berr_resp  = berr ? d_bresp   : rerr ? d_rresp   : i_rresp;

    // ------------------------------------------------------- s4: AXI -> APB
    wire [31:0]       paddr, pwdata;
    wire [NSLV-1:0]   psel;
    wire              penable, pwrite;
    wire [3:0]        pstrb;
    wire [2:0]        pprot;
    wire [NSLV*32-1:0] prdata;
    wire [NSLV-1:0]   pready, pslverr;

    axi2apb #(.IDW(SIDW), .NSLV(NSLV)) u_apb (
        .clk(clk), .rst_n(sys_rst_n), .pclken(1'b1),
        .s_axi_awid(s_awid[4*SIDW +: SIDW]), .s_axi_awaddr(s_awaddr[4*32 +: 32]),
        .s_axi_awlen(s_awlen[4*8 +: 8]), .s_axi_awsize(s_awsize[4*3 +: 3]),
        .s_axi_awburst(s_awburst[4*2 +: 2]), .s_axi_awprot(s_awprot[4*3 +: 3]),
        .s_axi_awvalid(s_awvalid[4]), .s_axi_awready(s_awready[4]),
        .s_axi_wdata(s_wdata[4*32 +: 32]), .s_axi_wstrb(s_wstrb[4*4 +: 4]),
        .s_axi_wlast(s_wlast[4]), .s_axi_wvalid(s_wvalid[4]), .s_axi_wready(s_wready[4]),
        .s_axi_bid(s_bid[4*SIDW +: SIDW]), .s_axi_bresp(s_bresp[4*2 +: 2]),
        .s_axi_bvalid(s_bvalid[4]), .s_axi_bready(s_bready[4]),
        .s_axi_arid(s_arid[4*SIDW +: SIDW]), .s_axi_araddr(s_araddr[4*32 +: 32]),
        .s_axi_arlen(s_arlen[4*8 +: 8]), .s_axi_arsize(s_arsize[4*3 +: 3]),
        .s_axi_arburst(s_arburst[4*2 +: 2]), .s_axi_arprot(s_arprot[4*3 +: 3]),
        .s_axi_arvalid(s_arvalid[4]), .s_axi_arready(s_arready[4]),
        .s_axi_rid(s_rid[4*SIDW +: SIDW]), .s_axi_rdata(s_rdata[4*32 +: 32]),
        .s_axi_rresp(s_rresp[4*2 +: 2]), .s_axi_rlast(s_rlast[4]),
        .s_axi_rvalid(s_rvalid[4]), .s_axi_rready(s_rready[4]),
        .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
        .pstrb(pstrb), .pprot(pprot), .prdata(prdata), .pready(pready), .pslverr(pslverr)
    );

    // debug-halt for Timer/WDT: debug_mode synchronised to pclk (= clk here)
    reg dbg_halt_q;
    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) dbg_halt_q <= 1'b0; else dbg_halt_q <= debug_mode;

    wire irq_uart, irq_gpio, irq_timer, irq_wdt, wdt_rst_w;

    apb_uart u_uart (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[0]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .prdata(prdata[0*32 +: 32]), .pready(pready[0]), .pslverr(pslverr[0]),
        .uart_tx_o(uart_tx_o), .uart_rx_i(uart_rx_i), .irq_o(irq_uart)
    );
    apb_gpio u_gpio (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[3]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .prdata(prdata[3*32 +: 32]), .pready(pready[3]), .pslverr(pslverr[3]),
        .gpio_i(gpio_i), .gpio_o(gpio_o), .gpio_oe(gpio_oe), .irq_o(irq_gpio)
    );
    apb_timer u_timer (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[4]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .prdata(prdata[4*32 +: 32]), .pready(pready[4]), .pslverr(pslverr[4]),
        .dbg_halt_i(dbg_halt_q), .irq_o(irq_timer)
    );
    apb_wdt #(.SAFETY(SAFETY_WDT)) u_wdt (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[5]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .prdata(prdata[5*32 +: 32]), .pready(pready[5]), .pslverr(pslverr[5]),
        .dbg_halt_i(dbg_halt_q), .lc_prod_i(1'b0), .wdt_clk_i(clk), .wdt_por_n(por_rst_n),
        .irq_o(irq_wdt), .wdt_rst_o(wdt_rst_w), .safety_req_o(wdt_safety_req),
        .wdt_cause_o(wdt_cause), .wdt_err_o(wdt_err)
    );
    assign wdt_rst      = wdt_rst_w;
    assign wdt_rst_hold = wdt_rst_w;

    wire irq_i2c, irq_spi, irq_can, irq_berr;

    apb_i2c u_i2c (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[1]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .prdata(prdata[1*32 +: 32]), .pready(pready[1]), .pslverr(pslverr[1]),
        .irq_o(irq_i2c),
        .scl_o(i2c_scl_o), .scl_oe(i2c_scl_oe), .scl_i(i2c_scl_i),
        .sda_o(i2c_sda_o), .sda_oe(i2c_sda_oe), .sda_i(i2c_sda_i)
    );
    apb_spi u_spi (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[2]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .prdata(prdata[2*32 +: 32]), .pready(pready[2]), .pslverr(pslverr[2]),
        .irq_o(irq_spi),
        .sck_o(spi_sck_o), .sck_oe(spi_sck_oe), .sck_i(spi_sck_i),
        .mosi_o(spi_mosi_o), .mosi_oe(spi_mosi_oe), .mosi_i(spi_mosi_i),
        .miso_i(spi_miso_i), .miso_o(spi_miso_o), .miso_oe(spi_miso_oe),
        .cs_n_o(spi_cs_n_o), .cs_n_oe(spi_cs_n_oe), .cs_n_i(spi_cs_n_i)
    );
    apb_can u_can (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[6]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .prdata(prdata[6*32 +: 32]), .pready(pready[6]), .pslverr(pslverr[6]),
        .irq_o(irq_can), .can_tx_o(can_tx_o), .can_rx_i(can_rx_i)
    );
    soc_sysctl u_sysctl (
        .pclk(clk), .presetn(sys_rst_n), .pclken(1'b1),
        .psel(psel[7]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
        .pwdata(pwdata), .pstrb(pstrb),
        .prdata(prdata[7*32 +: 32]), .pready(pready[7]), .pslverr(pslverr[7]),
        .rst_cause_i(rst_cause_full), .rst_cause_clr_o(rst_cause_clr),
        .has_lockstep_i(LOCKSTEP != 0), .has_ecc_i(MEM_ECC != 0 && MEM_READ_LATENCY != 0),
        .has_buserr_i(BUS_ERR_EN != 0), .wdt_cause_i(wdt_cause),
        .has_nmi_i(SAFETY_NMI != 0), .has_scrub_i(MEM_SCRUB != 0 && MEM_ECC != 0 && MEM_READ_LATENCY != 0),
        .safety_flags_i(safety_flags), .safety_flags_clr_o(safety_flags_clr),
        .sys_flags_i(sys_flags), .sys_flags_clr_o(sys_flags_clr),
        .dbg_is_err_o(dbg_is_err), .safety_evt_en_o(safety_evt_en), .safety_nmi_en_o(safety_nmi_en),
        .safety_cfg_lock_o(safety_cfg_lock),
        .safety_inj_o(safety_inj_unused), .safety_irq_o(irq_safety),
        .scrub_en_o(scrub_en), .scrub_exp_o(scrub_exp), .scrub_pass_i(scrub_pass),
        .lockstep_cmp_en_i(lockstep_cmp_en), .lockstep_selftest_o(lockstep_selftest),
        .lockstep_err_clr_o(lockstep_err_clr), .major_rst_en_o(major_rst_en),
        .ecc_ce_i(mem_ce), .ecc_ue_i(mem_ue), .ecc_src_sram_i(mem_err_sram), .ecc_addr_i(mem_err_addr),
        .ecc_inject_o(ecc_inject),
        .berr_i(berr_evt), .berr_multi_i(berr_multi), .berr_addr_i(berr_addr), .berr_write_i(berr),
        .berr_fetch_i(ierr && !rerr && !berr), .berr_resp_i(berr_resp),
        .wfi_cg_en_o(wfi_cg_en), .irq_o(irq_berr)
    );

    // ------------------------------------------- s5 / APB slot 8: QSPI flash XIP
    wire irq_xip;
    generate if (FLASH_XIP != 0) begin : g_xip
        xip_qspi #(.IDW(SIDW), .XIP_AW(24), .LINE_CRC(FLASH_LINE_CRC)) u_xip (
            .clk(clk), .rst_n(sys_rst_n),
            .pclken(1'b1), .psel(psel[8]), .penable(penable), .pwrite(pwrite), .paddr(paddr[11:0]),
            .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
            .prdata(prdata[8*32 +: 32]), .pready(pready[8]), .pslverr(pslverr[8]),
            .s_axi_awid(s_awid[5*SIDW +: SIDW]), .s_axi_awaddr(s_awaddr[5*32 +: 32]),
            .s_axi_awlen(s_awlen[5*8 +: 8]), .s_axi_awsize(s_awsize[5*3 +: 3]),
            .s_axi_awburst(s_awburst[5*2 +: 2]), .s_axi_awlock(s_awlock[5]),
            .s_axi_awcache(s_awcache[5*4 +: 4]), .s_axi_awprot(s_awprot[5*3 +: 3]),
            .s_axi_awvalid(s_awvalid[5]), .s_axi_awready(s_awready[5]),
            .s_axi_wdata(s_wdata[5*32 +: 32]), .s_axi_wstrb(s_wstrb[5*4 +: 4]),
            .s_axi_wlast(s_wlast[5]), .s_axi_wvalid(s_wvalid[5]), .s_axi_wready(s_wready[5]),
            .s_axi_bid(s_bid[5*SIDW +: SIDW]), .s_axi_bresp(s_bresp[5*2 +: 2]),
            .s_axi_bvalid(s_bvalid[5]), .s_axi_bready(s_bready[5]),
            .s_axi_arid(s_arid[5*SIDW +: SIDW]), .s_axi_araddr(s_araddr[5*32 +: 32]),
            .s_axi_arlen(s_arlen[5*8 +: 8]), .s_axi_arsize(s_arsize[5*3 +: 3]),
            .s_axi_arburst(s_arburst[5*2 +: 2]), .s_axi_arlock(s_arlock[5]),
            .s_axi_arcache(s_arcache[5*4 +: 4]), .s_axi_arprot(s_arprot[5*3 +: 3]),
            .s_axi_arvalid(s_arvalid[5]), .s_axi_arready(s_arready[5]),
            .s_axi_rid(s_rid[5*SIDW +: SIDW]), .s_axi_rdata(s_rdata[5*32 +: 32]),
            .s_axi_rresp(s_rresp[5*2 +: 2]), .s_axi_rlast(s_rlast[5]),
            .s_axi_rvalid(s_rvalid[5]), .s_axi_rready(s_rready[5]),
            .xip_dmode_o(xip_dmode), .xip_inv_o(xip_inv),   // to the I-cache (SoC v2.0 M4)
            .xip_ierr_o(xip_ierr),                          // safety_evt[3] (HSR-XIP-03)
            .cfg_lock_i(safety_cfg_lock),                   // SYSCTL LOCK (HSR-XIP-04)
            .irq_o(irq_xip),
            .qspi_sck_o(qspi_sck_o), .qspi_cs_n_o(qspi_cs_n_o),
            .qspi_io_o(qspi_io_o), .qspi_io_oe(qspi_io_oe), .qspi_io_i(qspi_io_i)
        );
    end else begin : g_noxip
        assign irq_xip     = 1'b0;
        assign xip_dmode   = 1'b0;
        assign xip_inv     = 1'b0;
        assign xip_ierr    = 1'b0;
        assign qspi_sck_o  = 1'b0;
        assign qspi_cs_n_o = 1'b1;
        assign qspi_io_o   = 4'b1100;
        assign qspi_io_oe  = 4'b1101;
    end endgenerate

    // PLIC ids: docs/html/integration/soc_resource_map.html (9 XIP, 10 safety, 11 safety WDT / 12 secure: reserved)
    assign irq_src = {5'b0, irq_safety, irq_xip, irq_berr, irq_can, irq_wdt, irq_timer, irq_gpio, irq_spi, irq_i2c, irq_uart};
endmodule
