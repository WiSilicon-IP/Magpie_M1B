#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# run_sg_crc.sh -- SpyGlass lint/lint_rtl of xip_qspi with LINE_CRC=1.
#   Output: build/lint/<ip>/  -- prints the error/warning summary line.
set -euo pipefail
IP=xip_qspi
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)   # package root, script-relative
cd "$ROOT"
[ -f flow/lib/env.sh ] && source flow/lib/env.sh >/dev/null
B=$ROOT/build/lint/${IP}_crc1
rm -rf "$B"; mkdir -p "$B"
sed "s#^#$ROOT/#" "ip/periph/$IP/rtl/$IP.f" > "$B/files.f"
WAIVE=""
[ -f "ip/periph/$IP/lint/$IP.awl" ] && WAIVE="read_file -type awl $ROOT/ip/periph/$IP/lint/$IP.awl"
[ -f ip/common/regs/lint/common.awl ] && WAIVE="$WAIVE
read_file -type awl $ROOT/ip/common/regs/lint/common.awl"
cat > "$B/run.tcl" <<EOF
new_project ${IP}_lint -force
set_option top $IP
set_option param {xip_qspi.LINE_CRC=1}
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
[ -f "$R" ] || { echo "LINT_RESULT: $IP no report (see $B/sg.log)"; exit 2; }
E=$(grep -cE '^\[[0-9A-F]+\].*[[:space:]](Error|Fatal)[[:space:]]' "$R" || true)
W=$(grep -cE '^\[[0-9A-F]+\].*[[:space:]]Warning[[:space:]]' "$R" || true)
echo "LINT_RESULT: $IP error=$E warning=$W"
[ "$E" = 0 ]
