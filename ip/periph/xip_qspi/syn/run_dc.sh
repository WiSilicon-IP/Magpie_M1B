#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# [LINE_CRC=1] run_dc.sh [period_ns] -- Design Compiler trial synthesis of xip_qspi (clock clk, reset rst_n)
#   on 28 nm STDCELL_SVT, SS 0.81 V 125 C (site tech/*.cfg, not delivered). Indicative only:
#   no wire-load/physical data, ideal clock. Output: build/syn/<ip>/
set -euo pipefail
IP=xip_qspi
PER=${1:-2.0}
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)   # package root, script-relative
cd "$ROOT"
source flow/lib/env.sh >/dev/null
set -a; . "$MAGPIE_ROOT/flow/asic/tech/process.cfg"; set +a   # macro / helper-cell names
B=$ROOT/build/syn/$IP${LINE_CRC:+_crc$LINE_CRC}
rm -rf "$B"; mkdir -p "$B"
DB=$(ls "$LIB_NLDM"/*/"$LIB_SS".db "$LIB_NLDM"/"$LIB_SS".db 2>/dev/null | head -1 || true)
[ -n "$DB" ] || { echo "SYN_RESULT: $IP no $LIB_SS.db under $LIB_NLDM"; exit 2; }
FILES=$(sed "s#^#$ROOT/#" "ip/periph/$IP/rtl/$IP.f" | tr '\n' ' ')
cat > "$B/dc.tcl" <<EOF
set_app_var search_path [list . [file dirname $DB]]
set_app_var target_library [list [file tail $DB]]
set_app_var link_library   [list * [file tail $DB]]
define_design_lib WORK -path $B/WORK
analyze -format verilog [list $FILES]
elaborate $IP -parameters "LINE_CRC=${LINE_CRC:-0}"
current_design $IP
link
create_clock -name pclk -period $PER [get_ports clk]
set_clock_uncertainty 0.1 [get_clocks pclk]
set_input_delay  [expr $PER*0.4] -clock pclk [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_output_delay [expr $PER*0.4] -clock pclk [all_outputs]
set_false_path -from [get_ports rst_n]
set_load 0.005 [all_outputs]
set_driving_cell -lib_cell $STDCELL_DRIVE_CELL [remove_from_collection [all_inputs] [get_ports clk]]
compile_ultra -no_autoungroup
report_qor              > $B/qor.rpt
report_area -hierarchy  > $B/area.rpt
report_timing -max_paths 5 > $B/timing.rpt
report_constraint -all_violators > $B/viol.rpt
report_power -analysis_effort low > $B/power.rpt
set nd2 [get_attribute [index_collection [get_lib_cells */$STDCELL_NAND2_CELL] 0] area]
echo "NAND2D1_AREA \$nd2" > $B/nand2.txt
write -format verilog -hierarchy -output $B/${IP}_netlist.v
exit
EOF
( cd "$B" && dc_shell -f dc.tcl > dc.log 2>&1 ) || true
AREA=$(awk '/Total cell area:/{print $4}' "$B/area.rpt" 2>/dev/null | head -1)
WNS=$(awk '/Critical Path Slack:/{print $4; exit}' "$B/qor.rpt" 2>/dev/null)
ND2=$(awk '{print $2}' "$B/nand2.txt" 2>/dev/null)
KGE=$(awk -v a="$AREA" -v n="$ND2" 'BEGIN{if(n>0) printf "%.2f", a/n/1000; else print "?"}')
PWR=$(awk '/^Total +[0-9]/{print $(NF-1), $NF; exit}' "$B/power.rpt" 2>/dev/null)
echo "SYN_RESULT: $IP period=${PER}ns area_um2=${AREA:-?} nand2_um2=${ND2:-?} kGE=$KGE wns=${WNS:-?} power=\"${PWR:-?}\""
