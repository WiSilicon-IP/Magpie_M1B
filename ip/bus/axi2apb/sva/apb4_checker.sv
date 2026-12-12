// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// apb4_checker.sv -- passive APB4 protocol checker for ONE APB slave port
// -----------------------------------------------------------------------------
// Instantiate (or bind) one per PSELx. All ports are inputs.
// PCLKEN: APB clock enable (tie 1'b1 when PCLK = ACLK). Every property is
// sampled only on edges where PCLKEN = 1, i.e. in the APB clock domain.
// Checks (AMBA APB, IHI0024 APB4):
//   APB_PENABLE_NO_PSEL  PENABLE only with PSEL (only if SHARED_PENABLE = 0;
//                        for a shared bus check PENABLE |-> |PSEL at bus level)
//   APB_SETUP_TO_ACCESS  setup phase (PSEL & !PENABLE) -> next: PSEL & PENABLE
//   APB_SETUP_STABLE     PADDR/PWRITE/PWDATA/PSTRB/PPROT unchanged setup->access
//   APB_WAIT_STABLE      access & !PREADY -> next: still access, payload stable
//   APB_ACCESS_END       access & PREADY  -> next: PENABLE low
//   APB_READ_PSTRB       read transfer -> PSTRB == 0
//   APB_NOX_*            no X on PSEL/PENABLE; payload / PREADY not X when used
// =============================================================================

`ifndef APB4_CHECKER_SV
`define APB4_CHECKER_SV

module apb4_checker #(
    parameter string  NAME     = "apb",
    parameter integer AW       = 32,
    parameter integer MAX_WAIT = 0,      // >0: PREADY watchdog in PCLK cycles
    parameter bit     SHARED_PENABLE = 1 // 1: PENABLE is the bus-wide signal
) (
    input logic          clk,
    input logic          rst_n,
    input logic          pclken,
    input logic [AW-1:0] paddr,
    input logic          psel,
    input logic          penable,
    input logic          pwrite,
    input logic [31:0]   pwdata,
    input logic [3:0]    pstrb,
    input logic [2:0]    pprot,
    input logic [31:0]   prdata,
    input logic          pready,
    input logic          pslverr
);

    int unsigned n_fail = 0, n_xfer = 0, n_wait = 0, n_err = 0;

    function automatic void fail(string tag, string msg);
        n_fail++;
        $error("[%s] %s: %s", NAME, tag, msg);
    endfunction

    default clocking cb @(posedge clk iff pclken); endclocking
    default disable iff (!rst_n);

    wire setup  = psel && !penable;
    wire access = psel &&  penable;
    wire [AW+32+4+3:0] pl = {paddr, pwrite, pwdata, pstrb, pprot};

    APB_NOX_CTRL: assert property (!$isunknown({psel, penable}))
        else fail("APB_NOX_CTRL", "PSEL/PENABLE X");
    APB_NOX_PAYLOAD: assert property (psel |-> !$isunknown({paddr, pwrite, pstrb, pprot}))
        else fail("APB_NOX_PAYLOAD", "payload X while PSEL");
    APB_NOX_PWDATA: assert property (psel && pwrite |-> !$isunknown(pwdata))
        else fail("APB_NOX_PWDATA", "PWDATA X in write");
    APB_NOX_PREADY: assert property (access |-> !$isunknown(pready))
        else fail("APB_NOX_PREADY", "PREADY X in access phase");
    APB_NOX_RESP: assert property (access && pready |-> !$isunknown(pslverr))
        else fail("APB_NOX_RESP", "PSLVERR X at transfer end");

    // PENABLE is normally a bus-wide signal shared by all completers, so on a
    // per-PSEL port it may be high while this PSEL is low (another slave's
    // access). Only check it when the port has a private PENABLE.
    generate if (!SHARED_PENABLE) begin : g_pen
        APB_PENABLE_NO_PSEL: assert property (penable |-> psel)
            else fail("APB_PENABLE_NO_PSEL", "PENABLE without PSEL");
    end endgenerate
    APB_SETUP_TO_ACCESS: assert property (setup |=> access)
        else fail("APB_SETUP_TO_ACCESS", "setup not followed by access");
    APB_SETUP_STABLE: assert property (setup |=> $stable(pl))
        else fail("APB_SETUP_STABLE", "payload changed setup->access");
    APB_WAIT_STABLE: assert property (access && !pready |=> access && $stable(pl))
        else fail("APB_WAIT_STABLE", "access phase not held during wait state");
    APB_ACCESS_END: assert property (access && pready |=> !(psel && penable))
        else fail("APB_ACCESS_END", "PENABLE still high after completed transfer");
    APB_READ_PSTRB: assert property (psel && !pwrite |-> pstrb == 4'b0000)
        else fail("APB_READ_PSTRB", "PSTRB must be 0 for reads");

    generate if (MAX_WAIT > 0) begin : g_wd
        APB_PREADY_WAIT: assert property (access |-> ##[0:MAX_WAIT] pready)
            else fail("APB_PREADY_WAIT", "PREADY timeout");
    end endgenerate

    // coverage
    APB_C_WAIT:   cover property (access && !pready ##1 access && pready);
    APB_C_ERR:    cover property (access && pready && pslverr);
    APB_C_B2B:    cover property (access && pready ##1 setup);
    APB_C_WRITE:  cover property (access && pready && pwrite);
    APB_C_READ:   cover property (access && pready && !pwrite);

    always @(posedge clk) if (rst_n && pclken && access) begin
        if (pready) begin n_xfer++; if (pslverr) n_err++; end
        else n_wait++;
    end

    final $display("[%s] APB4 checker: transfers=%0d wait-cycles=%0d pslverr=%0d failures=%0d",
                   NAME, n_xfer, n_wait, n_err, n_fail);

endmodule

`endif
