// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_mem_slave.sv -- behavioural AXI4 memory slave (32-bit data)
// -----------------------------------------------------------------------------
// * accepts several AW/AR (queued), W may arrive before AW
// * random READY on AW/W/AR and random VALID gaps on B/R
// * byte memory, power-on content = axi_tb_pkg::default_byte(addr)
// * beats whose address falls in [ERR_LO, ERR_HI] are answered with SLVERR
//   and are not written (whole-burst B = SLVERR if any beat is in the window)
// * responses in request order (legal for any ID pattern)
// =============================================================================
`ifndef AXI_MEM_SLAVE_SV
`define AXI_MEM_SLAVE_SV

module axi_mem_slave
    import axi_tb_pkg::*;
#(
    parameter string       NAME   = "slv",
    parameter integer      IDW    = 5,
    parameter logic [31:0] ERR_LO = 32'hFFFF_FFFF,
    parameter logic [31:0] ERR_HI = 32'h0000_0000
) (
    input  logic            clk,
    input  logic            rst_n,
    input  logic [IDW-1:0]  awid,
    input  logic [31:0]     awaddr,
    input  logic [7:0]      awlen,
    input  logic [2:0]      awsize,
    input  logic [1:0]      awburst,
    input  logic            awvalid,
    output logic            awready,
    input  logic [31:0]     wdata,
    input  logic [3:0]      wstrb,
    input  logic            wlast,
    input  logic            wvalid,
    output logic            wready,
    output logic [IDW-1:0]  bid,
    output logic [1:0]      bresp,
    output logic            bvalid,
    input  logic            bready,
    input  logic [IDW-1:0]  arid,
    input  logic [31:0]     araddr,
    input  logic [7:0]      arlen,
    input  logic [2:0]      arsize,
    input  logic [1:0]      arburst,
    input  logic            arvalid,
    output logic            arready,
    output logic [IDW-1:0]  rid,
    output logic [31:0]     rdata,
    output logic [1:0]      rresp,
    output logic            rlast,
    output logic            rvalid,
    input  logic            rready
);

    initial begin
        awready = 0; wready = 0; arready = 0; bvalid = 0; rvalid = 0;
    end

    int unsigned rdy_pct = 70;     // probability READY high on AW/W/AR
    int unsigned gap_pct = 30;     // probability of a VALID gap on B/R
    int unsigned max_q   = 4;      // request queue depth (AW and AR each)

    typedef struct { logic [IDW-1:0] id; logic [31:0] a; logic [7:0] len;
                     logic [2:0] size; logic [1:0] burst; } req_t;
    typedef struct { logic [31:0] d; logic [3:0] s; logic l; } wbeat_t;

    logic [7:0] mem[logic [31:0]];
    req_t   awq[$], arq[$];
    wbeat_t wq[$];
    struct { logic [IDW-1:0] id; logic [1:0] r; } bq[$];

    function automatic logic [7:0] rd_byte(logic [31:0] a);
        return mem.exists(a) ? mem[a] : default_byte(a);
    endfunction

    function automatic bit in_err(logic [31:0] a);
        return (a >= ERR_LO) && (a <= ERR_HI);
    endfunction

    function automatic bit coin(int unsigned pct);
        return ($urandom_range(99) < pct);
    endfunction

    // ---------------- request channels ----------------
    always @(posedge clk) begin
        if (!rst_n) begin
            awready <= 0; wready <= 0; arready <= 0;
            awq.delete(); arq.delete(); wq.delete();
        end else begin
            if (awvalid && awready) awq.push_back('{awid, awaddr, awlen, awsize, awburst});
            if (arvalid && arready) arq.push_back('{arid, araddr, arlen, arsize, arburst});
            if (wvalid && wready)   wq.push_back('{wdata, wstrb, wlast});
            awready <= (awq.size() + (awvalid && awready) < max_q) && coin(rdy_pct);
            arready <= (arq.size() + (arvalid && arready) < max_q) && coin(rdy_pct);
            wready  <= coin(rdy_pct);
        end
    end

    // ---------------- write engine ----------------
    always @(posedge clk) begin
        if (!rst_n) begin
            bq.delete();
        end else if (awq.size() > 0 && wq.size() >= awq[0].len + 1) begin
            automatic req_t q = awq.pop_front();
            automatic logic [1:0] r = OKAY;
            for (int i = 0; i <= q.len; i++) begin
                automatic wbeat_t w = wq.pop_front();
                automatic logic [31:0] ba = beat_addr(q.a, q.len, q.size, q.burst, i);
                if (w.l != (i == q.len))
                    $error("[%s] WLAST mismatch beat %0d len %0d", NAME, i, q.len);
                if (in_err(ba)) begin
                    r = SLVERR;
                end else begin
                    for (int b = 0; b < 4; b++)
                        if (w.s[b]) mem[{ba[31:2], 2'b00} + b] = w.d[8*b +: 8];
                end
            end
            bq.push_back('{q.id, r});
        end
    end

    // ---------------- B channel ----------------
    always @(posedge clk) begin
        if (!rst_n) begin
            bvalid <= 0; bid <= '0; bresp <= '0;
        end else begin
            if (bvalid && bready) begin
                void'(bq.pop_front());
                bvalid <= 0;
            end
            // bq[0] is the response presented / to present next
            if ((!bvalid || bready) && bq.size() > 0 && !coin(gap_pct)) begin
                bid    <= bq[0].id;
                bresp  <= bq[0].r;
                bvalid <= 1;
            end
        end
    end

    // ---------------- R channel ----------------
    int rbeat = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            rvalid <= 0; rid <= '0; rdata <= '0; rresp <= '0; rlast <= 0; rbeat = 0;
        end else begin
            if (rvalid && rready) begin
                rvalid <= 0;
                if (rlast) begin void'(arq.pop_front()); rbeat = 0; end
                else rbeat++;
            end
            if ((!rvalid || rready) && arq.size() > 0 && !coin(gap_pct)) begin
                automatic req_t q = arq[0];
                automatic logic [31:0] ba = beat_addr(q.a, q.len, q.size, q.burst, rbeat);
                logic [31:0] d;
                for (int b = 0; b < 4; b++) d[8*b +: 8] = rd_byte({ba[31:2], 2'b00} + b);
                rid    <= q.id;
                rdata  <= d;
                rresp  <= in_err(ba) ? SLVERR : OKAY;
                rlast  <= (rbeat == q.len);
                rvalid <= 1;
            end
        end
    end

endmodule

`endif
