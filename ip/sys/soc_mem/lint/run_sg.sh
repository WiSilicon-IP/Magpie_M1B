#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# run_sg.sh -- SpyGlass lint/lint_rtl on soc_mem_t28 (macro configuration with
#   empty macro stand-ins), SRAM and ROM parameter sets. Output: build/lint/soc_mem/
set -euo pipefail
cd "$(dirname "$0")/../../../.."   # package root, script-relative
source flow/lib/env.sh >/dev/null   # MAGPIE_ROOT + tech cfg
ROOT=$MAGPIE_ROOT
IPD=$ROOT/ip/sys/soc_mem
rc=0
for cfg in "sram:WORDS=32768 BANK_WORDS=8192 READ_ONLY=0" "rom:WORDS=4096 BANK_WORDS=4096 READ_ONLY=1"; do
  name=${cfg%%:*}; params=${cfg#*:}
  B=$ROOT/build/lint/soc_mem/$name; rm -rf "$B"; mkdir -p "$B"
  P=""; for kv in $params; do P="$P soc_mem_t28.$kv"; done
  WAIVE=""; [ -f "$IPD/lint/soc_mem.awl" ] && WAIVE="read_file -type awl $IPD/lint/soc_mem.awl"
  cat > "$B/run.tcl" <<EOF
new_project soc_mem_${name}_lint -force
set_option top soc_mem_t28
set_option language_mode mixed
set_option enableSV09 yes
set_option define {MAGPIE_T28_MACROS MAGPIE_SRAM_CELL=magpie_sram_bb MAGPIE_ROM_IS_ROMCELL MAGPIE_ROM_CELL=magpie_rom_bb}
set_option param {$P}
set_option stop {magpie_sram_bb magpie_rom_bb}
read_file -type verilog $IPD/syn/macro_stub.v $IPD/rtl/soc_mem_t28.v
$WAIVE
current_methodology \$env(SPYGLASS_HOME)/GuideWare/latest/block/rtl_handoff
run_goal lint/lint_rtl
write_report moresimple > $B/lint_rtl.moresimple.rpt
save_project
exit -force
EOF
  ( cd "$B" && timeout 900 sg_shell -tcl run.tcl < /dev/null > sg.log 2>&1 ) || true
  R=$B/lint_rtl.moresimple.rpt
  [ -f "$R" ] || { echo "LINT_RESULT: soc_mem/$name no report"; rc=2; continue; }
  E=$(grep -cE '^\[[0-9A-F]+\].*[[:space:]](Error|Fatal)[[:space:]]' "$R" || true)
  W=$(grep -cE '^\[[0-9A-F]+\].*[[:space:]]Warning[[:space:]]' "$R" || true)
  echo "LINT_RESULT: soc_mem/$name error=$E warning=$W"
  [ "$E" = 0 ] || rc=1
done
exit $rc
