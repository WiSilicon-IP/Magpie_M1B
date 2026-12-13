#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
src=$(cd "$(dirname "$0")" && pwd)
root=${M1B_ROOT:-$(cd "$src/../../.." && pwd)}
work=$(realpath -m "${WORK:-$root/build/spyglass}")
export SG_WAIVE=${SG_WAIVE:-1}
export SG_LINT_ONLY=${SG_LINT_ONLY:-0}
[[ $SG_WAIVE$SG_LINT_ONLY =~ ^[01][01]$ ]] || exit 2
export ICG_CELL=${ICG_CELL:-CKLNQD4BWP40P140}
export ICG_LIB=${ICG_LIB:-${LIB_NLDM:-}/${LIB_SS:-}.lib}
if [[ $# -eq 0 ]]; then set -- default p56 p78 safety; fi
for PROFILE in "$@"; do
    case $PROFILE in
        default) ;;
        p56|p78|safety|dcls) test -r "$ICG_LIB" || { echo 'Set ICG_LIB to the ICG Liberty file' >&2; exit 2; };;
        *) exit 2;;
    esac
    export PROFILE
    dir=$work/$PROFILE
    if [[ -e $dir ]]; then echo "Use a fresh WORK directory. Found $dir" >&2; exit 2; fi
    mkdir -p "$dir"
    cp "$src"/{run.tcl,cpu.sgdc,dcls.sgdc,latches.awl} "$dir/"
    "${PYTHON:-python3.12}" "$src/review.py" "$PROFILE" >"$dir/reviewed.awl"
    sed -e "s|^rtl/|$root/rtl/|" -e "s|^+incdir+rtl|+incdir+$root/rtl|" "$root/rtl/filelist.f" >"$dir/files.f"
    (cd "$dir"; export TMPDIR=$PWD; sg_shell -tcl run.tcl </dev/null >sg.log 2>&1)
done
"${PYTHON:-python3.12}" "$src/summarize.py" "$work" "$@"
