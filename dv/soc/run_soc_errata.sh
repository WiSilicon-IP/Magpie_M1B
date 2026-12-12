#!/usr/bin/env bash
# Baseline = the pre-fix DM/DTM/SoC top at a pinned commit (develop f28e4bf, before
# SOC-ERRATA-0004..0007 + SBA), so each errata test must fail there and pass on the working tree.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
OUT=${ERRATA_WORK:-"$ROOT/build/sim/soc_errata"}
mkdir -p "$OUT/baseline" "$OUT/fixed"
# The pinned top predates the lockstep/ECC ports of axi4_to_reg, soc_rstgen and soc_sysctl,
# so the baseline takes those three from the same commit as well.
for f in soc/rtl/dm.v soc/rtl/dtm.v soc/rtl/magpie_m1b_soc_top.v soc/rtl/axi4_to_reg.v soc/rtl/soc_rstgen.v soc/rtl/soc_sysctl.v; do
  git show "${ERRATA_BASE_REF:-f28e4bf}:$f" > "$OUT/baseline/$(basename "$f")" || exit 1
done
sed -e "s@^soc/rtl/dm.v\$@$OUT/baseline/dm.v@" \
    -e "s@^soc/rtl/dtm.v\$@$OUT/baseline/dtm.v@" \
    -e "s@^soc/rtl/magpie_m1b_soc_top.v\$@$OUT/baseline/magpie_m1b_soc_top.v@" \
    -e "s@^soc/rtl/axi4_to_reg.v\$@$OUT/baseline/axi4_to_reg.v@" \
    -e "s@^soc/rtl/soc_rstgen.v\$@$OUT/baseline/soc_rstgen.v@" \
    -e "s@^soc/rtl/soc_sysctl.v\$@$OUT/baseline/soc_sysctl.v@" \
    soc/rtl/magpie_soc.f > "$OUT/baseline/soc.f"
for version in baseline fixed; do
  work="$OUT/$version"
  if [[ $version = baseline ]]; then list="$work/soc.f"; else list=soc/rtl/magpie_soc.f; fi
  defines=()
  [[ $version = fixed ]] && defines=(+define+SBA_TEST)
  vcs "${defines[@]}" -full64 -sverilog -timescale=1ns/1ps -f "$list" dv/soc/tb_soc_errata.sv -top tb_soc_errata -Mdir="$work/csrc" -o "$work/simv" > "$work/compile.log" 2>&1 || exit 1
  tests=(normal command_reset resume_reset errata_0004 errata_0005 errata_0006 errata_0007)
  [[ $version = fixed ]] && tests+=(sba)
  for test in "${tests[@]}"; do
    magpie_throttle
    "$work/simv" +vcs+lic+wait "+$test" > "$work/$test.log" 2>&1
    rc=$?
    printf '%s %s rc=%s\n' "$version" "$test" "$rc"
    log="$work/$test.log"
    # VCS can return zero even after $fatal, so check the simulation text.
    if [[ $version = baseline ]]; then
      grep -E 'PASS|FAIL|failed|abstractcs|stale' "$log" | sed 's/^/    /' | head -3
      case $test in
        errata_0004) expected='inactive data0' ;;
        errata_0005) expected='resume ack lost' ;;
        errata_0006) expected='halt priority' ;;
        errata_0007) expected='postexec' ;;
        *) continue ;;
      esac
      grep -q 'Fatal:' "$log" && grep -q "$expected" "$log" || exit 1
      continue
    else
      [[ $rc = 0 ]] && ! grep -Eq 'Fatal:|Error:' "$log" || exit 1
      case $test in
        sba) grep -q 'PASS SBA word byte half burst ROM APB errors busy reset concurrent CPU' "$log" || exit 1 ;;
        normal) grep -q 'PASS JTAG resume' "$log" || exit 1 ;;
        command_reset) grep -q 'PASS reset aborted command; next command succeeds' "$log" || exit 1 ;;
        errata_*) grep -q "PASS $test" "$log" || exit 1 ;;
        resume_reset) grep -q 'PASS reset aborted resume with no stale ack' "$log" || exit 1 ;;
      esac
    fi
  done
done
