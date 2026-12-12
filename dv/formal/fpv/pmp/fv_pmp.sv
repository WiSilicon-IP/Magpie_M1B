// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
//
// fv_pmp.sv — rtl/pmp.v against an independent RISC-V privileged-spec PMP model
// (M-mode hart, 8 entries, 34-bit physical address arithmetic as in priv spec 3.7.1).
//   P01: fault_o == spec model for every cfg/addr combination
//   P02: same, restricted to pmpaddr[31:30] == 0 (addresses below 4 GiB)
//   P03: an unlocked entry never faults an M-mode access
//   P04: no matching entry -> no fault (M-mode default allow)
`include "def.vh"

module fv_pmp (
    input wire [32*8-1:0] pmp_addr,
    input wire [ 8*8-1:0] pmp_cfg,
    input wire [31:0]     req_addr,
    input wire            req_exec,
    input wire            req_write,
    input wire            req_read
);
    localparam N = 8;
    wire fault;
    pmp #(.PMP_ENTRIES(N)) u_dut (
        .pmp_addr_i (pmp_addr),
        .pmp_cfg_i  (pmp_cfg),
        .req_addr_i (req_addr),
        .req_exec_i (req_exec),
        .req_write_i(req_write),
        .req_read_i (req_read),
        .fault_o    (fault)
    );

    // Environment: one access type per request; reserved R=0/W=1 encodings excluded
    // (they are WARL-legalised in csr.v, checked separately as S03).
    integer e;
    always @* begin
        assume ((req_exec + req_write + req_read) == 1);
        for (e = 0; e < N; e = e + 1)
            assume (!(pmp_cfg[e*8+1] && !pmp_cfg[e*8+0]));
    end

    function automatic napot_hit(input [33:0] a34, input [31:0] pa);
        integer t, i;
        reg [31:0] m;
        begin
            t = 0;
            for (i = 0; i < 32; i = i + 1)
                if (pa[i] && (t == i)) t = i + 1;
            if (t >= 32) napot_hit = 1'b1;
            else begin
                m = ~((32'h1 << (t + 1)) - 32'h1);    // compare addr[33:t+3]
                napot_hit = ((a34[33:2] & m) == (pa & m));
            end
        end
    endfunction

    reg        ref_fault, ref_matched, any_locked_match;
    reg [33:0] a34, lo, hi;
    reg [ 7:0] c;
    reg [31:0] pa, pa_prev;
    reg        hit;
    integer r;
    always @* begin
        ref_fault = 1'b0; ref_matched = 1'b0; any_locked_match = 1'b0;
        a34 = {2'b00, req_addr};
        for (r = 0; r < N; r = r + 1) begin
            c       = pmp_cfg[r*8 +: 8];
            pa      = pmp_addr[r*32 +: 32];
            pa_prev = (r == 0) ? 32'h0 : pmp_addr[(r-1)*32 +: 32];
            lo = {pa_prev, 2'b00};
            hi = {pa, 2'b00};
            case (c[4:3])
                2'b01:   hit = (a34 >= lo) && (a34 < hi);
                2'b10:   hit = (a34[33:2] == pa);
                2'b11:   hit = napot_hit(a34, pa);
                default: hit = 1'b0;
            endcase
            if (hit && !ref_matched) begin
                ref_matched = 1'b1;
                any_locked_match = c[7];
                ref_fault = c[7] && !((req_exec && c[2]) || (req_write && c[1]) || (req_read && c[0]));
            end
        end
    end

    reg all_low;
    integer q;
    always @* begin
        all_low = 1'b1;
        for (q = 0; q < N; q = q + 1)
            if (pmp_addr[q*32 + 30] || pmp_addr[q*32 + 31]) all_low = 1'b0;
    end

`ifdef PMP_TOR4G_EXAMPLE
    // Directed witness for finding FV-PMP-01: entry 0 = locked TOR covering [0, 4 GiB) with no
    // permissions (pmpaddr0 = 0x4000_0000 encodes top = 2^32). Spec: every access faults.
    always @* begin
        assume (pmp_addr[31:0] == 32'h4000_0000);
        assume (pmp_cfg[7:0] == 8'b1_00_01_000);
        for (e = 1; e < N; e = e + 1) assume (pmp_cfg[e*8 +: 8] == 8'h00);
        E01_tor_4g_must_fault: assert (fault);
    end
`endif
    always @* begin
        `ifndef NO_P01
        P01_pmp_matches_spec:           assert (fault == ref_fault);
`endif
        if (all_low) P02_pmp_matches_spec_below_4g: assert (fault == ref_fault);
        `ifndef NO_P03
        if (!ref_matched || !any_locked_match) P03_P04_no_fault_unless_locked_match: assert (!fault);
`endif
    end
endmodule
