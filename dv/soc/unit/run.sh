#!/usr/bin/env bash
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
OUT=${UNIT_OUT:-"$ROOT/build/sim/soc_errata_0003_unit"}
RTL=${UNIT_RTL:-soc/rtl}
mkdir -p "$OUT"
status=0
compile() {
 local name=$1; shift
 vcs -full64 -sverilog -timescale=1ns/1ps "$@" -top "${name}_tb" -Mdir="$OUT/${name}_csrc" -o "$OUT/${name}_simv" -l "$OUT/${name}_compile.log" >"$OUT/${name}_compile.stdout" 2>&1 || return 1
}
run() {
 local name=$1 label=$2; shift 2
 magpie_throttle
 "$OUT/${name}_simv" +vcs+lic+wait "$@" >"$OUT/${label}.log" 2>&1 || { echo "FAIL $label"; status=1; return; }
 if ! grep -q '^PASS ' "$OUT/${label}.log"; then echo "FAIL $label (no PASS)"; status=1; else echo "PASS $label"; fi
}
base=(); [ "$RTL" != soc/rtl ] && base=(+define+BASELINE)
compile plic "$RTL/soc_plic.v" dv/soc/unit/plic_tb.sv || exit 1
compile bridge "${base[@]}" "$RTL/axi4_to_reg.v" dv/soc/unit/bridge_tb.sv || exit 1
compile reset "$RTL/soc_rstgen.v" dv/soc/unit/reset_tb.sv || exit 1
if [ "$RTL" = soc/rtl ]; then
 compile berr -f soc/rtl/magpie_soc.f dv/soc/unit/berr_tb.sv || exit 1
else
 sed "s@^soc/rtl/@$RTL/@" soc/rtl/magpie_soc.f > "$OUT/baseline.f"
 compile berr -f "$OUT/baseline.f" dv/soc/unit/berr_tb.sv || exit 1
fi
for i in 1 2 3 4; do run plic "plic_$i" "+case=$i"; done
for i in 1 2; do run bridge "bridge_$i" "+case=$i"; done
run reset reset
run berr berr
exit "$status"
