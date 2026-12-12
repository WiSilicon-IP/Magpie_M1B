# =============================================================================
# DC trial synthesis for the bus-line IPs (indicative only, not sign-off)
#   cd ip/bus/axi_xbar/syn && TOP=<axi_xbar|axi2apb|bus_sys> dc_shell -f dc.tcl
# Library: 28 nm STDCELL_SVT, SS 0.81 V 125 C (decision D5), from
#          the site tech config (tech/*.cfg, not delivered) via flow/lib/env.sh (LIB_NLDM, LIB_SS).
# Clock  : PERIOD (ns, default 1.40 = ~714 MHz, M1A core class)
# I/O    : input/output delay = 30 % of period on all ports (block budget)
# =============================================================================
set top    [expr {[info exists env(TOP)]    ? $env(TOP)    : "axi_xbar"}]
set period [expr {[info exists env(PERIOD)] ? $env(PERIOD) : 1.40}]
set here   [file normalize [file dirname [info script]]]
set bus    [file normalize $here/../..]
set out    $here/work/$top
file mkdir $out

set_host_options -max_cores 12
set lib $env(LIB_NLDM)/$env(LIB_SS).db
set_app_var search_path   [list . $env(LIB_NLDM)]
set_app_var target_library $lib
set_app_var link_library   [list * $lib]

define_design_lib WORK -path $out/WORK
set files [list $bus/axi_xbar/rtl/axi_par_lib.v $bus/axi_xbar/rtl/axi_xbar_decerr.v $bus/axi_xbar/rtl/axi_xbar.v \
                $bus/axi2apb/rtl/axi2apb.v]
set dtop $top
if {$top eq "bus_sys"} {
    lappend files $bus/axi_xbar/lint/bus_sys_lint_top.v
    set dtop bus_sys_lint_top
}
analyze -format verilog $files
set par [expr {[info exists env(PARITY)] ? $env(PARITY) : 0}]
if {$par > 0 && $top eq "axi2apb"} { elaborate $dtop -parameters "PARITY=$par,APB_PARITY=1" } elseif {$par > 0} { elaborate $dtop -parameters "PARITY=$par" } else { elaborate $dtop }
set out $here/work/${top}_p$par; file mkdir $out
if {$par == 0} { current_design $dtop }   ;# a parameterised elaborate leaves its design current
link
uniquify

create_clock -name clk -period $period [get_ports clk]
set_clock_uncertainty 0.05 [get_clocks clk]
set_clock_transition  0.05 [get_clocks clk]
set in_ports [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_input_delay  [expr {0.3 * $period}] -clock clk $in_ports
set_output_delay [expr {0.3 * $period}] -clock clk [all_outputs]
set_false_path -from [get_ports rst_n]
set_driving_cell -lib_cell $env(STDCELL_DRIVE_CELL) $in_ports
set_load 0.005 [all_outputs]
set_max_fanout 32 $dtop

compile_ultra -no_autoungroup

report_qor                         > $out/qor.rpt
report_timing -max_paths 5 -nets   > $out/timing.rpt
report_area -hierarchy             > $out/area.rpt
report_power                       > $out/power.rpt
report_constraint -all_violators   > $out/violators.rpt
check_design                       > $out/check_design.rpt

# NAND2-equivalent gate count
set nd2 [get_attribute [get_lib_cells */$env(STDCELL_NAND2_CELL)] area]
set tot [get_attribute [current_design] area]
if {$tot eq ""} { redirect -variable a {report_area}; regexp {Total cell area:\s+([0-9.]+)} $a -> tot }
set wns [get_attribute [get_timing_paths -max_paths 1] slack]
set fp [open $out/summary.txt w]
puts $fp "top=$top period_ns=$period corner=$env(LIB_SS)"
puts $fp "cell_area_um2=$tot nand2_um2=$nd2 kGE=[format %.2f [expr {$tot / $nd2 / 1000.0}]]"
puts $fp "wns_ns=$wns"
close $fp
write -format verilog -hierarchy -output $out/${dtop}.vg
exit
