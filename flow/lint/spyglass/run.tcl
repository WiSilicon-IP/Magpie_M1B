# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
new_project cpu -force
set_option top cpu_m1b_top
set_option language_mode mixed
set_option enableSV09 yes
if {$env(PROFILE) ne "default"} {
    set params {ISSUE_WIDTH=2 FETCH64=1 BP_EXPORT_REG=1 RF_LATCH=1 IBUF_LATCH=1 Y_CARRY_SELECT=1 PIPELINED_BTB=1 MUL_FAST_WB=1 IBUF_SPARSE=1 DBG_PARALLEL=1 INSTRET_FAST=1}
    if {$env(PROFILE) ne "p56"} {lappend params TRIGGER_EARLY=1 STALL_PARALLEL=1}
    if {$env(PROFILE) eq "safety"} {lappend params RV32A=1 BUS_ERR_EN=1 PMP_ENTRIES=8 NMI_EN=1}
    set opts {}
    foreach p $params {lappend opts cpu_m1b_top.$p}
    set_option param $opts
    set_option define "M1B_ICG_CELL=$env(ICG_CELL)"
    read_file -type gateslib $env(ICG_LIB)
    if {$env(SG_WAIVE) eq "1"} {read_file -type awl latches.awl}
}
if {$env(SG_WAIVE) eq "1"} {read_file -type awl reviewed.awl}
read_file -type sourcelist files.f
read_file -type sgdc cpu.sgdc
current_methodology $env(SPYGLASS_HOME)/GuideWare/latest/block/rtl_handoff
set goals {lint/lint_rtl}
if {$env(SG_LINT_ONLY) eq "0"} {
    lappend goals cdc/clock_reset_integrity cdc/cdc_verify_struct rdc/rdc_verify_struct
}
foreach goal $goals {
    set tag [file tail $goal]
    current_goal $goal -top cpu_m1b_top
    run_goal
    write_report moresimple > $tag.rpt
    write_report waiver > $tag.waiver.rpt
}
save_project
exit -force
