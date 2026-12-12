// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Set SOC_ICG_CELL and the four SOC_ICG_*_PORT macros in the technology flow
// to instantiate an integrated cell. Without them use the synthesizable model.
module soc_icg(input wire clk_i, input wire en_i, output wire clk_o);
`ifdef SOC_ICG_CELL
    `SOC_ICG_CELL u_cell (
        .`SOC_ICG_CLK_PORT (clk_i),
        .`SOC_ICG_EN_PORT  (en_i),
        .`SOC_ICG_TEST_PORT(1'b0),
        .`SOC_ICG_OUT_PORT (clk_o)
    );
`else
    reg en_latched;
    always @* if (!clk_i) en_latched = en_i;
    assign clk_o = clk_i & en_latched;
`endif
endmodule
