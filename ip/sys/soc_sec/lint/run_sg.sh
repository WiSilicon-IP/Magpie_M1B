#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# SpyGlass lint/lint_rtl (rtl_handoff) for soc_sec and for dtm/dm with AUTH=1.
# Usage: ip/sys/soc_sec/lint/run_sg.sh [soc_sec|dtm_auth]...
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd); cd "$ROOT"
source flow/lib/env.sh >/dev/null 2>&1
rc=0
for T in ${*:-soc_sec dtm_auth}; do
  B=$ROOT/build/lint/$T; rm -rf "$B"; mkdir -p "$B"
  case $T in
    soc_sec)  sed "s#^#$ROOT/#" ip/sys/soc_sec/rtl/soc_sec.f > "$B/files.f"; TOP=soc_sec; PAR="" ;;
    dtm_auth) printf "%s\n" "$ROOT/soc/rtl/dm.v" "$ROOT/soc/rtl/dtm.v" > "$B/files.f"; TOP=dtm
              PAR="set_option param {dtm.AUTH=1}" ;;
    *) echo "unknown $T"; rc=1; continue ;;
  esac
  WAIVE=""
  [ -f ip/sys/soc_sec/lint/soc_sec.awl ] && WAIVE="read_file -type awl $ROOT/ip/sys/soc_sec/lint/soc_sec.awl"
  [ -f ip/common/regs/lint/common.awl ] && WAIVE="$WAIVE
read_file -type awl $ROOT/ip/common/regs/lint/common.awl"
  cat > "$B/run.tcl" <<EOF
new_project ${T}_lint -force
set_option top $TOP
$PAR
set_option language_mode mixed
set_option enableSV09 yes
read_file -type sourcelist $B/files.f
$WAIVE
current_methodology \$env(SPYGLASS_HOME)/GuideWare/latest/block/rtl_handoff
run_goal lint/lint_rtl
write_report moresimple > $B/lint_rtl.moresimple.rpt
save_project
exit -force
EOF
  ( cd "$B" && timeout 900 sg_shell -tcl run.tcl < /dev/null > sg.log 2>&1 ) || true
  R=$B/lint_rtl.moresimple.rpt
  [ -f "$R" ] || { echo "LINT_RESULT: $T no report (see $B/sg.log)"; rc=2; continue; }
  E=$(grep -cE '^\[[0-9A-F]+\].*[[:space:]](Error|Fatal)[[:space:]]' "$R" || true)
  W=$(grep -cE '^\[[0-9A-F]+\].*[[:space:]]Warning[[:space:]]' "$R" || true)
  echo "LINT_RESULT: $T error=$E warning=$W"
  [ "$E" = 0 ] || rc=1
done
exit $rc
