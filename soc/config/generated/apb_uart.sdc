# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# Block-level constraints, example budget.
create_clock -name pclk -period 2.0 [get_ports pclk]
set_clock_uncertainty -setup 0.08 [get_clocks pclk]
set_clock_uncertainty -hold 0.03 [get_clocks pclk]
set_input_delay 0.8 -clock pclk [remove_from_collection [all_inputs] [get_ports {pclk presetn}]]
set_output_delay 0.8 -clock pclk [all_outputs]
set_false_path -from [get_ports presetn]
