# SpyGlass lint (GuideWare rtl_handoff, lint/lint_rtl) for the bus-line IPs
# usage: cd ip/bus/<ip>/lint && sg_shell -tcl lint.tcl   (IP=axi_xbar|axi2apb)
set ip   [expr {[info exists env(IP)] ? $env(IP) : "axi_xbar"}]
set par  [expr {[info exists env(PARITY)] ? $env(PARITY) : 0}]
set here [file normalize [file dirname [info script]]]
set bus  [file normalize $here/../..]

new_project work/sg_${ip}_p$par -force
set_option enableSV09 yes
set_option language_mode mixed
set_option allow_module_override yes
switch $ip {
    axi_xbar {
        read_file -type verilog $bus/axi_xbar/rtl/axi_par_lib.v
        read_file -type verilog $bus/axi_xbar/rtl/axi_xbar_decerr.v
        read_file -type verilog $bus/axi_xbar/rtl/axi_xbar.v
        set_option top axi_xbar
    }
    axi2apb {
        read_file -type verilog $bus/axi_xbar/rtl/axi_par_lib.v
        read_file -type verilog $bus/axi2apb/rtl/axi2apb.v
        set_option top axi2apb
    }
    bus_sys {
        read_file -type verilog $bus/axi_xbar/rtl/axi_par_lib.v
        read_file -type verilog $bus/axi_xbar/rtl/axi_xbar_decerr.v
        read_file -type verilog $bus/axi_xbar/rtl/axi_xbar.v
        read_file -type verilog $bus/axi2apb/rtl/axi2apb.v
        read_file -type verilog $bus/axi_xbar/lint/bus_sys_lint_top.v
        set_option top bus_sys_lint_top
    }
}
if {$par > 0} { set_option param "[get_option top].PARITY=$par" }
read_file -type awl $here/waivers.awl
current_methodology $env(SPYGLASS_HOME)/GuideWare/latest/block/rtl_handoff
current_goal lint/lint_rtl -top [get_option top]
run_goal
write_report moresimple > work/sg_${ip}_p${par}_moresimple.rpt
write_report summary    > work/sg_${ip}_p${par}_summary.rpt
exit -force
