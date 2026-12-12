#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# run.sh [--macro] [--cov] -- soc_mem_t28 unit test with VCS.
#   default : behavioural bank models (magpie_spram_model / magpie_sprom_model)
#   --macro : 28 nm compiler macro Verilog models (tt0p9v25c, UNIT_DELAY); cell
#             names and location from flow/asic/tech/process.cfg (MEM_*), override the
#             location with $MAGPIE_MEM_ROOT,
#             outside the repo.
#   Uses soc/rtl/axi4_to_reg.v; if it does not yet have READ_LATENCY, applies
#   ../patches/axi4_to_reg_read_latency.diff to a copy under build/.
set -euo pipefail
MACRO=0; COVF=0
for a in "$@"; do case $a in --macro) MACRO=1;; --cov) COVF=1;; *) echo "usage: $0 [--macro] [--cov]"; exit 2;; esac; done
cd "$(dirname "$0")/../../../.."   # package root, script-relative
source flow/lib/env.sh >/dev/null   # MAGPIE_ROOT + tech cfg (MEMORY_ROOT, LIB_*)
set -a; . "$MAGPIE_ROOT/flow/asic/tech/process.cfg"; set +a   # macro / helper-cell names
ROOT=$MAGPIE_ROOT
IPD=ip/sys/soc_mem
B=$ROOT/build/sim/soc_mem$([ $MACRO = 1 ] && echo _macro || true)
rm -rf "$B"; mkdir -p "$B"

A2R=soc/rtl/axi4_to_reg.v
if ! grep -q READ_LATENCY "$A2R"; then
    mkdir -p "$B/p/soc/rtl"
    cp soc/rtl/axi4_to_reg.v soc/rtl/magpie_soc_top.v "$B/p/soc/rtl/"
    patch -s -p1 -d "$B/p" < "$IPD/patches/axi4_to_reg_read_latency.diff"
    A2R=$B/p/soc/rtl/axi4_to_reg.v
fi

# init images: word i = (i * 0x9E3779B9) ^ seed  (same function as the TB)
awk 'BEGIN{for(i=0;i<32768;i++){x=(i*2654435769)%4294967296; printf "%08x\n", xor(x,1515847680)}}' > "$B/sram_init.hex"
awk 'BEGIN{for(i=0;i<4096;i++){x=(i*2654435769)%4294967296; printf "%08x\n", xor(x,3235774464)}}' > "$B/rom_init.hex"

EXTRA=()
if [ $MACRO = 1 ]; then
    MR=${MAGPIE_MEM_ROOT:-$MEM_GEN_ROOT}
    SRAM_CELL=$MEM_SRAM_CELL; ROM_CELL=$MEM_ROM_CELL
    SV=$MR/$MEM_SRAM_DIR/VERILOG/${MEM_SRAM_DIR}_tt0p9v25c.v
    RV=$MR/$MEM_ROM_DIR/VERILOG/${MEM_ROM_DIR}_tt0p9v25c.v
    [ -f "$SV" ] && [ -f "$RV" ] || { echo "macro models not found under $MR"; exit 2; }
    # ROM macro content file (read by the macro model from the run directory)
    awk '{printf "@%08X %s\n", NR-1, $1}' "$B/rom_init.hex" > "$B/$ROM_CELL.rom.v"
    EXTRA=(+define+MAGPIE_T28_MACROS +define+MAGPIE_SRAM_CELL=$SRAM_CELL +define+MAGPIE_ROM_IS_ROMCELL
           +define+MAGPIE_ROM_CELL=$ROM_CELL +define+MAGPIE_MACRO_PRELOAD +define+UNIT_DELAY
           "$SV" "$RV")
fi

COV=""; [ $COVF = 1 ] && COV="-cm line+cond+fsm+tgl+branch -cm_dir $B/cov.vdb"
vcs -full64 -sverilog -timescale=1ns/1ps -j12 -q -Mdir="$B/csrc" -o "$B/simv" -l "$B/compile.log" $COV \
    "${EXTRA[@]}" -f "$IPD/rtl/soc_mem_t28.f" "$A2R" "$IPD/dv/tb_soc_mem_t28.sv" -top tb_soc_mem_t28 >/dev/null
rm -f "$ROOT/.fsm.sch.verilog.xml"
( cd "$B" && ./simv $COV -l sim.log >/dev/null ) || true
grep -h TB_RESULT "$B/sim.log" | tail -1
grep -q "TB_RESULT: PASS" "$B/sim.log"
