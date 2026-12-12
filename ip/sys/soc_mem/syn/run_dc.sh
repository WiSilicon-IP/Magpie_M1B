#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# run_dc.sh [period_ns] [--stub] -- DC trial synthesis of soc_mem_t28
#   (SRAM 128 KB = 4 x SRAM_BANK, ROM 16 KB = 1 x ROM_4K). Links the macro .db
#   (ssg0p81v125c) named in flow/asic/tech/process.cfg (outside the repo; override the
#   location with $MAGPIE_MEM_ROOT) so area and timing include the macros;
#   --stub uses empty stand-ins (syn/macro_stub.v) for a glue-only result.
#   Output: build/syn/soc_mem/<cfg>/
set -euo pipefail
PER=${1:-2.5}; STUB=0; [ "${2:-}" = "--stub" ] && STUB=1
cd "$(dirname "$0")/../../../.."   # package root, script-relative
source flow/lib/env.sh >/dev/null   # MAGPIE_ROOT + tech cfg (MEMORY_ROOT, LIB_*)
set -a; . "$MAGPIE_ROOT/flow/asic/tech/process.cfg"; set +a   # macro / helper-cell names
ROOT=$MAGPIE_ROOT
DB=$(ls "$LIB_NLDM"/*/"$LIB_SS".db "$LIB_NLDM"/"$LIB_SS".db 2>/dev/null | head -1 || true)
IPD=$ROOT/ip/sys/soc_mem
MR=${MAGPIE_MEM_ROOT:-$MEM_GEN_ROOT}
SDB=$MR/$MEM_SRAM_DIR/NLDM/${MEM_SRAM_DIR}_ssg0p81v125c.db
RDB=$MR/$MEM_ROM_DIR/NLDM/${MEM_ROM_DIR}_ssg0p81v125c.db
if [ $STUB = 1 ] || [ ! -f "$SDB" ] || [ ! -f "$RDB" ]; then
    STUB=1; MLIBS=""; SRC="$IPD/syn/macro_stub.v $IPD/rtl/soc_mem_t28.v"
    DEFS="MAGPIE_T28_MACROS MAGPIE_SRAM_CELL=magpie_sram_bb MAGPIE_ROM_IS_ROMCELL MAGPIE_ROM_CELL=magpie_rom_bb"
else
    MLIBS="$SDB $RDB"; SRC="$IPD/rtl/soc_mem_t28.v"
    DEFS="MAGPIE_T28_MACROS MAGPIE_SRAM_CELL=$MEM_SRAM_CELL MAGPIE_ROM_IS_ROMCELL MAGPIE_ROM_CELL=$MEM_ROM_CELL"
fi
for cfg in sram:WORDS=32768,BANK_WORDS=8192,READ_ONLY=0 rom:WORDS=4096,BANK_WORDS=4096,READ_ONLY=1; do
  name=${cfg%%:*}; params=${cfg#*:}
  B=$ROOT/build/syn/soc_mem/$name$([ $STUB = 1 ] && echo _stub || true); rm -rf "$B"; mkdir -p "$B"
  cat > "$B/dc.tcl" <<EOF
set_app_var search_path [list . [file dirname $DB]]
set_app_var target_library [list [file tail $DB]]
set_app_var link_library   [concat * [file tail $DB] [list $MLIBS]]
define_design_lib WORK -path $B/WORK
analyze -format verilog -define {$DEFS} [list $SRC]
elaborate soc_mem_t28 -parameters "$params"
link
set_dont_touch [get_cells -hier -filter "ref_name==$MEM_SRAM_CELL || ref_name==$MEM_ROM_CELL"]
create_clock -name clk -period $PER [get_ports clk]
set_clock_uncertainty 0.1 [get_clocks clk]
set_input_delay  [expr $PER*0.4] -clock clk [remove_from_collection [all_inputs] [get_ports clk]]
set_output_delay [expr $PER*0.4] -clock clk [all_outputs]
set_load 0.005 [all_outputs]
set_driving_cell -lib_cell $STDCELL_DRIVE_CELL [remove_from_collection [all_inputs] [get_ports clk]]
compile_ultra -no_autoungroup
report_qor              > $B/qor.rpt
report_area -hierarchy  > $B/area.rpt
report_timing -max_paths 5 > $B/timing.rpt
report_power -analysis_effort low > $B/power.rpt
exit
EOF
  ( cd "$B" && dc_shell -f dc.tcl > dc.log 2>&1 ) || true
  AREA=$(awk '/Total cell area:/{print $4}' "$B/area.rpt" 2>/dev/null | head -1)
  MAC=$(awk '/Macro\/Black Box area:/{print $4}' "$B/area.rpt" 2>/dev/null | head -1)
  WNS=$(awk '/Critical Path Slack:/{print $4; exit}' "$B/qor.rpt" 2>/dev/null)
  echo "SYN_RESULT: soc_mem_t28/$name period=${PER}ns stub=$STUB total_area_um2=${AREA:-?} macro_area_um2=${MAC:-?} wns=${WNS:-?}"
done
