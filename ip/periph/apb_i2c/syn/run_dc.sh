#!/bin/bash
# DC trial synthesis: ip/periph/apb_i2c/syn/run_dc.sh  (env PERIOD=<ns> optional)
set -e
H=$(cd "$(dirname "$0")" && pwd)
source "$H/../../../../flow/lib/env.sh" >/dev/null 2>&1
mkdir -p "$H/work"; cd "$H/work"
dc_shell -f "$H/dc.tcl" > dc.log 2>&1
cat summary.txt
