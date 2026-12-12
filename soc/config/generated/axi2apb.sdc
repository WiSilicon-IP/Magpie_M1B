# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# Block-level constraints, example budget.
create_clock -name clk -period 2.0 [get_ports clk]
set_clock_uncertainty -setup 0.08 [get_clocks clk]
set_clock_uncertainty -hold 0.03 [get_clocks clk]
set_input_delay 0.8 -clock clk [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_output_delay 0.8 -clock clk [all_outputs]
set_false_path -from [get_ports rst_n]
