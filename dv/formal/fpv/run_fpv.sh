#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
#
# run_fpv.sh — open-source formal property verification (yosys + yosys-slang + SymbiYosys).
#
#   dv/formal/fpv/run_fpv.sh [-r v11|v12] [-d depth] [-m bmc|cover|prove] [-e engine] [-D DEF]... job...
#
#   -r NAME  : result directory name (default "dev")
#   -g REV   : take rtl/ from git revision REV (default: working tree rtl/); e.g. -r v11 -g aab6e1b
#   FPV_OVERLAY="a.v b.v" : replace rtl files by basename (candidate fixes), rtl/ is never touched
#   jobs   : pmp_ref csr_blk lockstep_cmp guard1 guard2 guard3 ecc_codec  (or "all")
#   M1B P2.0: the 4-stage core harness (core_*, core_bpfree_*, unr_*) is retired; the 3-stage core
#   properties live in dv/formal/cpu (run.sh).
#
# Results: build/formal/fpv/<rtl>/<job>_<mode>/  + build/formal/fpv/<rtl>/summary.tsv
# Tools : $FPV_OSS (default ~/tools/oss/oss-cad-suite) — OSS CAD Suite, user install, no sudo.
# Load  : honours flow/lib/throttle.sh (magpie_throttle) and runs every solver under nice.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
FPV="$ROOT/dv/formal/fpv"
OSS="${FPV_OSS:-$HOME/tools/oss/oss-cad-suite}"
[ -x "$OSS/bin/sby" ] || OSS="$HOME/project/tools/oss/oss-cad-suite-20261126"
[ -x "$OSS/bin/sby" ] || OSS="$ROOT/../../tools/oss/oss-cad-suite"   # project-tree install
export PATH="$OSS/bin:$PATH"
# shellcheck disable=SC1091
source "$ROOT/flow/lib/throttle.sh"

REV=dev; GITREV=""; DEPTH=""; MODE=bmc; ENGINE=""; DEFS=(); TIMEOUT="${FPV_TIMEOUT:-7200}"
while getopts "r:g:d:m:e:D:t:" o; do
  case $o in
    r) REV=$OPTARG ;; g) GITREV=$OPTARG ;; d) DEPTH=$OPTARG ;; m) MODE=$OPTARG ;; e) ENGINE=$OPTARG ;;
    D) DEFS+=("$OPTARG") ;; t) TIMEOUT=$OPTARG ;; *) exit 2 ;;
  esac
done
shift $((OPTIND-1))
JOBS=("$@"); [ ${#JOBS[@]} -eq 0 ] && JOBS=(all)
[ "${JOBS[0]}" = all ] && JOBS=(pmp_ref csr_blk lockstep_cmp guard1 guard2 guard3 ecc_codec)

command -v sby >/dev/null || { echo "sby not found (FPV_OSS=$OSS)"; exit 127; }

OUT="$ROOT/build/formal/fpv/$REV"
RTL="$OUT/rtl.$$"   # per-invocation copy so parallel invocations do not race
trap 'rm -rf "$RTL"' EXIT
mkdir -p "$OUT"
rm -rf "$RTL"
if [ -n "$GITREV" ]; then
  mkdir -p "$RTL" && git -C "$ROOT" archive "$GITREV" rtl | tar -x -C "$RTL" --strip-components=1 || { echo "bad git rev $GITREV"; exit 3; }
else
  cp -r "$ROOT/rtl" "$RTL"
fi
# Optional candidate-fix patches: FPV_PATCH="a.diff b.diff" (git-style a/rtl/... paths), applied in order.
for pd in ${FPV_PATCH:-}; do ( cd "$RTL" && patch -s -p2 < "$pd" ) || { echo "patch $pd does not apply"; exit 4; }; echo "[fpv] patch $pd"; done
# Optional candidate-fix overlay: FPV_OVERLAY="file1.v file2.v" replaces rtl files by basename.
for ov in ${FPV_OVERLAY:-}; do cp "$ov" "$RTL/$(basename "$ov")" || exit 4; echo "[fpv] overlay $ov"; done
# Formal-only harness transform on the scratch copy: make functions automatic. Old-style
# static functions called from several processes elaborate in yosys-slang as one shared
# variable with conflicting drivers; synthesis treats them as automatic anyway.
perl -pi -e "s/\bfunction\s+(?!automatic)/function automatic /" "$RTL"/*.v

defs_slang=""; for d in "${DEFS[@]:-}"; do [ -n "$d" ] && defs_slang+=" -D $d"; done
# Core sources = rtl/core.f (the 3-stage core without the cpu_m1b_top wrapper).
CORE_SRC=$(grep -E '^rtl/.*\.(v|vh)$' "$ROOT/rtl/core.f" | tr '\n' ' ')

mk_sby() {  # job mode depth engine -> stdout
  local job=$1 mode=$2 depth=$3 engine=$4 top params files script post=""
  case $job in
    pmp_ref)
      top=fv_pmp; params=""; files="rtl/def.vh rtl/pmp.v pmp/fv_pmp.sv" ;;
    csr_blk)
      top=fv_csr; params="-G PMP_ENTRIES=8"; files="rtl/def.vh rtl/csr.v csr/fv_csr.sv" ;;
    guard1|guard2|guard3)
      top=fv_guard; params="-G OFFSET=${job#guard}"
      files="rtl/cpu_m1b_lockstep.v lockstep/fv_guard.sv" ;;
    lockstep_cmp)
      # Lockstep comparator / error logic with the shadow core's outputs as cut points.
      top=fv_lockstep; params=""
      files="$CORE_SRC rtl/cpu_m1b_top.v rtl/cpu_m1b_lockstep.v lockstep/fv_lockstep.sv"
      post=$'cutpoint w:u_dut.s_out\nopt_clean' ;;
    ecc_codec)
      # SEC-DED (39,32) codec with address folding (combinational, depth 1 is enough).
      top=fv_ecc; params=""
      files="ecc/fv_ecc.sv ip/sys/soc_mem/rtl/soc_secded_39_32.v" ;;
    *) echo "unknown job $job" >&2; return 1 ;;
  esac
  cat <<EOF
[options]
mode $mode
depth $depth

[engines]
$engine

[script]
plugin -i slang
read_slang -D SYNTHESIS -D FORMAL$defs_slang -I . --top $top $params $(for f in $files; do echo -n "$(basename "$f") "; done | sed 's/def.vh //')
${FPV_SCRIPT_PRE:-}
prep -top $top
${post:-}
${FPV_SCRIPT_EXTRA:-}

[files]
$(for f in $files; do case $f in rtl/*) echo "$RTL/${f#rtl/}" ;; ip/*) echo "$ROOT/$f" ;; *) echo "$FPV/$f" ;; esac; done)
EOF
}

SUM="$OUT/summary.tsv"
result=0
for job in "${JOBS[@]}"; do
  case $job in
    guard[123]|lockstep_cmp)
        if [[ "$MODE" = cover ]]; then d=${DEPTH:-15}; else d=${DEPTH:-10}; fi ;;
    *) d=${DEPTH:-4} ;;
  esac
  case $MODE in
    bmc)   e=${ENGINE:-"smtbmc --keep-going bitwuzla"} ;;
    cover) e=${ENGINE:-"smtbmc bitwuzla"} ;;
    prove) e=${ENGINE:-"smtbmc bitwuzla"} ;;
  esac
  name="${job}_${MODE}"
  dir="$OUT/$name"
  mk_sby "$job" "$MODE" "$d" "$e" > "$OUT/$name.sby" || exit 2
  magpie_throttle
  echo "[fpv] $(date +%T) $REV $name depth=$d engine='$e'"
  ( cd "$OUT" && rm -rf "$name" && timeout "$TIMEOUT" nice -n 15 sby -f "$name.sby" ) > "$OUT/$name.log" 2>&1
  rc=$?
  st=$(grep -oE 'DONE \([A-Z]+' "$OUT/$name.log" | tail -1 | sed 's/DONE (//')
  [ -z "$st" ] && st="RC$rc"
  fails=$(grep -oE '(failed assertion|reached cover statement|unreached cover statement) [^ ]+' "$OUT/$name.log" | sort -u | tr '\n' ';')
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%F_%T)" "$REV" "$name" "$d" "$st" "$fails" >> "$SUM"
  [[ "$rc" = 0 && "$st" = PASS ]] || result=1
  echo "[fpv] $name -> $st  $fails"
done
exit "$result"
