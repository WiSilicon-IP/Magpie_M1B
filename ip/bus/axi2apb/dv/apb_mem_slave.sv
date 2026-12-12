// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// apb_mem_slave.sv -- behavioural APB4 completer with memory (bus-line TB)
// -----------------------------------------------------------------------------
// * random wait states (0..MAX_WAIT PCLK cycles) via PREADY
// * PSLVERR for word offsets >= ERR_OFS within the 4 KB slot; such writes are
//   ignored, such reads return garbage (TB does not compare them)
// * transfer completes on PSEL & PENABLE & PREADY & PCLKEN
// * power-on content = axi_tb_pkg::default_byte(PADDR + lane)
// =============================================================================
`ifndef APB_MEM_SLAVE_SV
`define APB_MEM_SLAVE_SV

module apb_mem_slave
    import axi_tb_pkg::*;
#(
    parameter string  NAME     = "apb",
    parameter integer ERR_OFS  = 12'hF00,
    parameter integer MAX_WAIT = 3
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        pclken,
    input  logic [31:0] paddr,
    input  logic        psel,
    input  logic        penable,
    input  logic        pwrite,
    input  logic [31:0] pwdata,
    input  logic [3:0]  pstrb,
    input  logic [2:0]  pprot,
    output logic [31:0] prdata,
    output logic        pready,
    output logic        pslverr
);

    logic [7:0] mem[logic [31:0]];
    int unsigned mem_ver = 0;     // bumps on every write: re-triggers prdata
    int unsigned wait_left;
    int unsigned n_wr = 0, n_rd = 0;
    int unsigned wait_hist[0:15];

    // wait-state count of the last completed transfer (for TB coverage)
    int unsigned last_wait;
    event        xfer_ev;

    wire err = (paddr[11:0] >= ERR_OFS);

    function automatic logic [7:0] rd_byte(logic [31:0] a);
        return mem.exists(a) ? mem[a] : default_byte(a);
    endfunction

    // combinational read data / response while in access phase
    always_comb begin
        if (mem_ver == 32'hFFFF_FFFF) prdata = 0;   // sensitivity on mem_ver
        for (int b = 0; b < 4; b++) prdata[8*b +: 8] = rd_byte({paddr[31:2], 2'b00} + b);
        if (psel && penable && err) prdata = 32'hDEAD_BEEF;
        pslverr = psel && penable && pready && err;
    end

    int unsigned cnt;
    always @(posedge clk) begin
        if (!rst_n) begin
            pready <= 1'b0;
            cnt    = 0;
            wait_left = 0;
        end else if (pclken) begin
            if (psel && !penable) begin
                // setup phase: decide the number of wait states
                wait_left = $urandom_range(MAX_WAIT);
                cnt = 0;
                pready <= (wait_left == 0);
            end else if (psel && penable) begin
                if (pready) begin
                    // transfer completes at this edge
                    if (pwrite && !err) begin
                        for (int b = 0; b < 4; b++)
                            if (pstrb[b]) mem[{paddr[31:2], 2'b00} + b] = pwdata[8*b +: 8];
                        mem_ver++;
                    end
                    if (pwrite) n_wr++; else n_rd++;
                    last_wait = cnt;
                    wait_hist[(cnt > 15) ? 15 : cnt]++;
                    -> xfer_ev;
                    pready <= 1'b0;
                end else begin
                    cnt++;
                    pready <= (cnt >= wait_left);
                end
            end else begin
                pready <= 1'b0;
            end
        end
    end

endmodule

`endif
