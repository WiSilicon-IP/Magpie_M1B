// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
module magpie_example_wave;
 initial if ($test$plusargs("wave")) begin
   $vcdplusfile("wave.vpd");
   $vcdpluson(0, tb_magpie_soc);
 end
endmodule
