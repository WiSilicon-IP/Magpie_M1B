# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# Block-level constraints, example budget.
create_clock -name clk -period 2.0 [get_ports clk]
set_clock_uncertainty -setup 0.08 [get_clocks clk]
set_clock_uncertainty -hold 0.03 [get_clocks clk]
create_clock -name tck -period 20.0 [get_ports tck]
set_clock_uncertainty 0.2 [get_clocks tck]
set_clock_groups -asynchronous -group {clk} -group {tck}
set_input_delay 8.0 -clock tck [get_ports {tms tdi}]
set_output_delay 8.0 -clock tck -clock_fall [get_ports tdo]
set_input_delay 0.8 -clock clk [remove_from_collection [all_inputs] [get_ports {clk por_n tck tms tdi}]]
set_output_delay 0.8 -clock clk [remove_from_collection [all_outputs] [get_ports tdo]]
set_false_path -from [get_ports por_n]
