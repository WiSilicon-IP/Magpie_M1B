#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# RTL-vs-RTL Formality: dtm/dm with AUTH = 0 (this branch) against the
# unmodified dtm/dm of BASE (default: the merge base with develop).
# The new auth_* inputs are unmatched (unused when AUTH = 0); the new outputs
# authdata_we_o / authdata_wdata_o are unmatched and not compared.
# Usage: ip/sys/soc_sec/lec/run_fm_auth0.sh [BASE]
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
BASE=${1:-$(git merge-base HEAD develop)}
W="$ROOT/flow/sim/work/soc_sec/fm_auth0"
rm -rf "$W"; mkdir -p "$W/ref"
git show "$BASE:rtl/soc/dm.v"  > "$W/ref/dm.v"
git show "$BASE:rtl/soc/dtm.v" > "$W/ref/dtm.v"
cat > "$W/fm.tcl" <<EOF
set hdlin_unresolved_modules black_box
read_verilog -container r -libname WORK -01 { $W/ref/dm.v $W/ref/dtm.v }
set_top r:/WORK/dtm
read_verilog -container i -libname WORK -01 { $ROOT/soc/rtl/dm.v $ROOT/soc/rtl/dtm.v }
set_top i:/WORK/dtm    ;# AUTH defaults to 0
match
report_unmatched_points -compare_rule > $W/unmatched.rpt
set ok [verify]
report_status > $W/status.rpt
if {\$ok} { puts "FM_RESULT: PASS" } else { puts "FM_RESULT: FAIL"; report_failing_points > $W/failing.rpt }
exit
EOF
(cd "$W" && timeout 3000 fm_shell -f fm.tcl < /dev/null > fm.log 2>&1)
grep -h "FM_RESULT\|Passing (equivalent)\|Failing (not equivalent)\|Unverified\|Aborted" "$W/fm.log" | head -8
echo "base $BASE"
