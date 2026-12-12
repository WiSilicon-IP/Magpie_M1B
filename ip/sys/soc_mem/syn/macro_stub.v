// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1A — see LICENSE for terms.
// Empty port-compatible stand-ins for the compiler macros, used only for
// wrapper lint and for DC trial synthesis without macro .db files.
`default_nettype none
module magpie_sram_bb (
    input  wire        CLK, CEB, WEB,
    input  wire [12:0] A,
    input  wire [31:0] D, BWEB,
    input  wire        AWT, SLP, SD,
    output wire [31:0] Q
);
endmodule
module magpie_rom_bb (
    input  wire        CLK, CEB,
    input  wire [11:0] A,
    input  wire        SLP,
    input  wire [1:0]  RTSEL, PTSEL, TRB,
    output wire [31:0] Q
);
endmodule
`default_nettype wire
