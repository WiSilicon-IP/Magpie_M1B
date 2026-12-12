// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// =============================================================================
// axi_par_lib.v -- AXI4 interface parity helpers (safety mechanism R11)
// -----------------------------------------------------------------------------
// Convention (used by axi_xbar, axi2apb, axi_par_gen, axi_par_term):
//   * odd parity: chk = ~^(bits), so an all-zero field has chk = 1
//   * one check bit per byte of a field, LSB byte first; a partial top byte
//     gets its own bit
//   * check-bit vector layouts (fields packed LSB first):
//       AxCHK  = { ctl1, ctl0, len, id[IDC-1:0], addr[AW/8-1:0] }
//                ctl0 = ~^{AxLOCK, AxBURST, AxSIZE}, ctl1 = ~^{AxPROT, AxCACHE}
//       WCHK   = { ~^{WLAST, WSTRB}, data[DW/8-1:0] }
//       BCHK   = { ~^BRESP, id[IDC-1:0] }
//       RCHK   = { ~^{RLAST, RRESP}, id[IDC-1:0], data[DW/8-1:0] }
//     IDC = ceil(IDW/8).  Widths: AxCK = AW/8+IDC+3, WCK = DW/8+1,
//     BCK = IDC+1, RCK = DW/8+IDC+1.
//   * handshake checks (PARITY >= 2): xVALIDCHK = ~xVALID, xREADYCHK = ~xREADY
// =============================================================================

`default_nettype none

// per-byte odd parity of a W-bit vector
module axi_par_odd #(
    parameter integer W = 8,
    parameter integer N = (W + 7) / 8
) (
    input  wire [W-1:0] d,
    output wire [N-1:0] p
);
    genvar k;
    generate
        for (k = 0; k < N; k = k + 1) begin : g_b
            localparam integer LO = 8 * k;
            localparam integer HI = (8 * k + 7 < W) ? 8 * k + 7 : W - 1;
            assign p[k] = ~^d[HI:LO];
        end
    endgenerate
endmodule

// AW / AR channel check bits
module axi_par_ax #(
    parameter integer AW  = 32,
    parameter integer IDW = 4,
    parameter integer IDC = (IDW + 7) / 8,
    parameter integer CK  = AW / 8 + IDC + 3
) (
    input  wire [IDW-1:0] id,
    input  wire [AW-1:0]  addr,
    input  wire [7:0]     len,
    input  wire [2:0]     size,
    input  wire [1:0]     burst,
    input  wire           lock,
    input  wire [3:0]     cache,
    input  wire [2:0]     prot,
    output wire [CK-1:0]  chk
);
    wire [AW/8-1:0] pa;
    wire [IDC-1:0]  pi;
    axi_par_odd #(.W(AW))  u_a (.d(addr), .p(pa));
    axi_par_odd #(.W(IDW)) u_i (.d(id),   .p(pi));
    assign chk = { ~^{prot, cache}, ~^{lock, burst, size}, ~^len, pi, pa };
endmodule

// W channel check bits
module axi_par_w #(
    parameter integer DW = 32,
    parameter integer CK = DW / 8 + 1
) (
    input  wire [DW-1:0]   data,
    input  wire [DW/8-1:0] strb,
    input  wire            last,
    output wire [CK-1:0]   chk
);
    wire [DW/8-1:0] pd;
    axi_par_odd #(.W(DW)) u_d (.d(data), .p(pd));
    assign chk = { ~^{last, strb}, pd };
endmodule

// B channel check bits
module axi_par_b #(
    parameter integer IDW = 4,
    parameter integer IDC = (IDW + 7) / 8,
    parameter integer CK  = IDC + 1
) (
    input  wire [IDW-1:0] id,
    input  wire [1:0]     resp,
    output wire [CK-1:0]  chk
);
    wire [IDC-1:0] pi;
    axi_par_odd #(.W(IDW)) u_i (.d(id), .p(pi));
    assign chk = { ~^resp, pi };
endmodule

// R channel check bits
module axi_par_r #(
    parameter integer DW  = 32,
    parameter integer IDW = 4,
    parameter integer IDC = (IDW + 7) / 8,
    parameter integer CK  = DW / 8 + IDC + 1
) (
    input  wire [IDW-1:0] id,
    input  wire [DW-1:0]  data,
    input  wire [1:0]     resp,
    input  wire           last,
    output wire [CK-1:0]  chk
);
    wire [DW/8-1:0] pd;
    wire [IDC-1:0]  pi;
    axi_par_odd #(.W(DW))  u_d (.d(data), .p(pd));
    axi_par_odd #(.W(IDW)) u_i (.d(id),   .p(pi));
    assign chk = { ~^{last, resp}, pi, pd };
endmodule

`default_nettype wire
