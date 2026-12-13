# Run from the repository root.
file mkdir [file join [pwd] build dc]
set_app_var alib_library_analysis_path [file join [pwd] build dc]

set top_name cpu_m1b_top
set target_period_ns 1.43
if {[info exists ::env(M1B_PERIOD_NS)]} {
    set target_period_ns $::env(M1B_PERIOD_NS)
    if {![string is double -strict $target_period_ns] || $target_period_ns <= 0} {
        error "Invalid M1B_PERIOD_NS"
    }
}
set target_library_path "$::env(PDK_DB)"

set_app_var search_path [list . rtl [file dirname $target_library_path]]
set_app_var target_library [list $target_library_path]
set_app_var link_library [concat "*" [list $target_library_path] [list dw_foundation.sldb]]
set_app_var synthetic_library [list dw_foundation.sldb]
set_app_var hdlin_enable_vpp true
set_app_var hdlin_infer_multibit default_all

file mkdir reports db work logs
define_design_lib WORK -path work

# Optional native CPU configuration. Keep the original FF defaults.
array set cfg {RF_LATCH 0 IBUF_LATCH 0 Y_CARRY_SELECT 0 PIPELINED_BTB 0 MUL_FAST_WB 0 IBUF_SPARSE 0 DBG_PARALLEL 0 INSTRET_FAST 0 TRIGGER_EARLY 0 STALL_PARALLEL 0 FETCH64 0 ISSUE_WIDTH 1 BP_EXPORT_REG 0}
set filelist rtl/filelist.f
if {[info exists ::env(M1B_DCLS)] && $::env(M1B_DCLS)} {
    set top_name m1b_dcls_syn
    set filelist flow/asic/reference/m1b_dcls.f
    array unset cfg
    array set cfg {ISSUE_WIDTH 1 FETCH64 0 OPTIMIZED 0 SHADOW_BP 0 OFFSET 2}
}
set overrides {}
foreach key [array names cfg] {
    if {![info exists ::env($key)]} {continue}
    set value $::env($key)
    if {($key eq "ISSUE_WIDTH" && $value ni {1 2}) ||
        ($key eq "OFFSET" && $value ni {1 2 3}) ||
        ($key ni {ISSUE_WIDTH OFFSET} && $value ni {0 1})} {
        error "Invalid $key configuration"
    }
    set cfg($key) $value
    lappend overrides "$key=>$value"
}
if {$top_name eq "m1b_dcls_syn"} {
    if {($cfg(ISSUE_WIDTH) == 2 && !$cfg(FETCH64)) ||
        ($cfg(OPTIMIZED) && $cfg(ISSUE_WIDTH) != 2)} {
        error "Dual issue requires FETCH64=1 and OPTIMIZED requires dual issue"
    }
    set use_icg $cfg(OPTIMIZED)
} else {
    set use_icg [expr {$cfg(RF_LATCH) || $cfg(IBUF_LATCH)}]
    if {$cfg(Y_CARRY_SELECT) && $cfg(ISSUE_WIDTH) != 2} {
        error "Y_CARRY_SELECT requires ISSUE_WIDTH=2"
    }
    if {($cfg(IBUF_SPARSE) || $cfg(PIPELINED_BTB) || $cfg(IBUF_LATCH) || $cfg(ISSUE_WIDTH) == 2) && !$cfg(FETCH64)} {
        error "IBUF_SPARSE, PIPELINED_BTB, IBUF_LATCH and dual issue require FETCH64=1"
    }
}
set vcs_args "-f $filelist"
if {$use_icg} {
    if {![info exists ::env(M1B_ICG_CELL)] ||
        ![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $::env(M1B_ICG_CELL)]} {
        error "Select M1B_ICG_CELL from the target library"
    }
    append vcs_args " +define+M1B_ICG_CELL=$::env(M1B_ICG_CELL)"
}
analyze -format sverilog -vcs $vcs_args
if {[llength $overrides]} {
    elaborate $top_name -parameters [join $overrides ,]
    if {![sizeof_collection [get_designs -quiet $top_name]]} {
        rename_design [get_object_name [index_collection [get_designs ${top_name}_*] 0]] $top_name
    }
} else {
    elaborate $top_name
}
current_design $top_name
if {![link]} {error "Unresolved references in $top_name"}
check_design > reports/check_design.rpt

create_clock -name clk -period $target_period_ns [get_ports clk]
set_clock_uncertainty 0.05 [get_clocks clk]
set_input_delay 0.10 -clock clk [remove_from_collection [all_inputs] [get_ports clk]]
set_output_delay 0.10 -clock clk [all_outputs]
set_driving_cell -lib_cell $env(STDCELL_DRIVE_CELL) [remove_from_collection [all_inputs] [get_ports clk]]
set_load 0.01 [all_outputs]

compile_ultra

report_qor > reports/qor.rpt
report_area -hierarchy > reports/area.rpt
report_timing -delay_type max -max_paths 20 -nworst 5 > reports/timing.rpt
report_power -analysis_effort low > reports/power.rpt
report_constraint -all_violators > reports/constraints.rpt
write -format ddc -hierarchy -output db/${top_name}.ddc
write -format verilog -hierarchy -output db/${top_name}.mapped.v

quit
