#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""Generate and assemble M1B programs in isolated per-seed directories."""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[3]
WORK = Path(os.environ.get("RISCVDV_WORK", str(REPO / "build/riscvdv"))).resolve()
RISCV_DV = WORK / "generator"
SPIKE = os.environ.get("SPIKE", "spike")
GCC = os.environ.get("RISCV_GCC", "riscv64-unknown-elf-gcc")
OBJCOPY = os.environ.get("RISCV_OBJCOPY", "riscv64-unknown-elf-objcopy")
NM = os.environ.get("RISCV_NM", "riscv64-unknown-elf-nm")
GEN_TARGET = "rv32imc"
ISA = "rv32imc_zba_zbb_zbs_zicond_zicsr_zifencei"   # M1A A2 (ADR-0026)
MABI = "ilp32"
SPIKE_ISA = "rv32imc_zba_zbb_zbs_zicond_zicsr_zifencei_zicntr"   # M1A A2

def run_cmd(cmd: list[str], cwd: Path, log: Path, env: dict[str, str] | None = None) -> None:
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("w", encoding="utf-8") as fh:
        proc = subprocess.run(cmd, cwd=cwd, env=env, stdout=fh, stderr=subprocess.STDOUT, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"command failed rc={proc.returncode}: {' '.join(cmd)}; see {log}")


def gen_core(seed: int, out: Path, instr_cnt: int) -> Path:
    """Run pyflow using the private target installed by setup.py."""
    env = os.environ.copy()
    env["PATH"] = str(WORK / "bin") + ":" + env["PATH"]
    env["PYTHONPATH"] = str(RISCV_DV / "pygen") + (":" + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    testlist = out / "testlist.yaml"
    text = (ROOT / "config" / "testlist.yaml").read_text(encoding="utf-8")
    text = re.sub(r"--instr_cnt=\d+", f"--instr_cnt={instr_cnt}", text)
    testlist.write_text(text, encoding="utf-8")
    cmd = [
        sys.executable, str(RISCV_DV / "run.py"),
        "--target", GEN_TARGET,
        "--simulator", "pyflow",
        "--steps", "gen",
        "--testlist", str(testlist),
        "--test", "m1_rv32imc_arith",
        "--iterations", "1",
        "--seed", str(seed),
        "--output", str(out / "riscv_dv_out"),
        "--isa", ISA,
        "--priv", "m",
        "--mabi", MABI,
    ]
    run_cmd(cmd, ROOT, out / "riscvdv_gen.log", env)
    asm = out / "riscv_dv_out/asm_test/m1_rv32imc_arith_0.S"
    if not asm.exists():
        raise FileNotFoundError(asm)
    return asm


def adapt_asm(src: Path, dst: Path) -> None:
    lines = src.read_text(encoding="utf-8").splitlines()
    out: list[str] = []
    inserted = False
    skip_to_illegal_handler = False
    in_test_done = False
    in_ecall_handler = False
    patched_resume = False
    skip_restore_until_mret = False
    skip_old_advance = 0
    cause_reg = "x6"
    tmp_reg = "x15"
    for line in lines:
        # M1A A2 misa-parity: riscv-dv init emits `csrw 0x301(misa), xN`. The DUT's misa is
        # WARL READ-ONLY (write ignored, spec-legal); Spike's misa is WRITABLE and the init
        # value clears B -> every injected Zb op traps illegal on Spike only (real divergence,
        # found by inject_zb). Neutralize the write IDENTICALLY for both sides.
        if re.search(r"csrw\s+0x301,", line):
            out.append(line.replace(line.strip(), "nop  # adapt: misa write dropped (DUT misa is WARL read-only; Spike misa writable)"))
            continue
        if skip_restore_until_mret:
            if line.strip().startswith("mret"):
                skip_restore_until_mret = False
            continue
        if skip_to_illegal_handler:
            if line.strip().startswith("illegal_instr_handler:"):
                skip_to_illegal_handler = False
            else:
                continue
        if skip_old_advance:
            skip_old_advance -= 1
            continue
        if line.strip().startswith("test_done:"):
            in_test_done = True
        elif in_test_done and line.strip() == "ecall":
            out.append("                  j write_tohost")
            in_test_done = False
            continue
        elif in_test_done and line and not line.startswith(" "):
            in_test_done = False
        if line.strip().startswith("mtvec_handler:"):
            out.append(line)
            out.append("                  j j18_resume_trap_handler")
            skip_to_illegal_handler = True
            continue
        if line.strip().startswith("ecall_handler:"):
            out.append(line)
            out.append("                  j j18_resume_trap_handler")
            in_ecall_handler = True
            continue
        if in_ecall_handler:
            if line.strip().startswith("illegal_instr_handler:"):
                in_ecall_handler = False
            else:
                continue
        cause_match = re.search(r"csrr\s+(x\d+),\s+0x342\s+# MCAUSE", line)
        if cause_match:
            cause_reg = cause_match.group(1)
        if "li x" in line and "# ILLEGAL_INSTRUCTION" in line:
            tmp_match = re.search(r"li\s+(x\d+),", line)
            if tmp_match:
                tmp_reg = tmp_match.group(1)
            out.extend([
                f"                  li {tmp_reg}, 0x3 # BREAKPOINT",
                f"                  beq {cause_reg}, {tmp_reg}, j18_resume_trap_handler",
                f"                  li {tmp_reg}, 0x4 # LOAD_ADDRESS_MISALIGNED",
                f"                  beq {cause_reg}, {tmp_reg}, j18_resume_trap_handler",
                f"                  li {tmp_reg}, 0x6 # STORE_ADDRESS_MISALIGNED",
                f"                  beq {cause_reg}, {tmp_reg}, j18_resume_trap_handler",
            ])
        if line.strip().startswith("illegal_instr_handler:") and not patched_resume:
            out.append(line)
            out.append("j18_resume_trap_handler:")
            patched_resume = True
            continue
        if patched_resume and line.strip().startswith("csrr  x") and "0x341" in line:
            out.extend([
                "                  csrr  x6, 0x341",
                "                  lhu   x15, 0(x6)",
                "                  andi  x15, x15, 3",
                "                  li    x31, 3",
                "                  bne   x15, x31, 1f",
                "                  addi  x6, x6, 4",
                "                  j     2f",
                "1:                addi  x6, x6, 2",
                "2:                csrw  0x341, x6",
                "                  mret",
            ])
            skip_old_advance = 2
            skip_restore_until_mret = True
            patched_resume = False
            continue
        out.append(line)
        if not inserted and line.strip().startswith("main:"):
            out.extend([
                "                  # M1 J18 synchronous-trap smoke stream",
                "                  ecall",
                "                  ebreak",
                "                  .word 0x00000000",
                "                  la x5, j18_misalign_data",
                "                  lw x6, 1(x5)",
                "                  sw x6, 2(x5)",
                "                  # M1 J14 supported-CSR lockstep sweep",
                "                  csrr x5, 0x300",
                "                  csrrw x6, 0x340, x5",
                "                  csrr x5, 0x340",
                "                  csrrs x6, 0x300, x0",
                "                  csrrc x6, 0x304, x0",
                "                  csrr x6, 0x305",
                "                  csrr x6, 0x341",
                "                  csrr x6, 0x342",
                "                  csrr x6, 0x343",
                "                  csrr x6, 0x344",
                "                  csrr x6, 0xc00",
                "                  csrr x6, 0xc80",
                "                  csrr x6, 0xc02",
                "                  csrr x6, 0xc82",
                "                  csrrw x6, 0x340, x0",
            ])
            inserted = True
        if line.strip() == ".section .data":
            out.extend([
                ".align 2",
                "j18_misalign_data:",
                ".word 0x11223344",
            ])
    dst.write_text("\n".join(out) + "\n", encoding="utf-8")


def build_firmware(work: Path) -> None:
    include_user = RISCV_DV / "user_extension"
    cmd = [
        GCC, "-Os", f"-march={ISA}", f"-mabi={MABI}",
        "-nostartfiles", "-nostdlib", "-ffreestanding",
        "-I", str(include_user),
        "-Wl,-Bstatic,-T," + str(ROOT / "firmware.lds") + ",--strip-debug",
        "-o", "firmware.elf", "firmware.S",
    ]
    run_cmd(cmd, work, work / "firmware_build.log")


def prepare(seed):
    from inject_zb import inject_zb
    work = WORK / 'runs' / f'seed_{seed}'
    work.mkdir(parents=True, exist_ok=False)
    src = gen_core(seed, work, args.instructions)
    fw = work / 'firmware.S'
    adapt_asm(src, fw)
    inject_zb(fw, rot0=seed % 100)
    if args.probes or args.latency:
        data = fw.read_text()
        if data.count("test_done:") != 1:
            raise ValueError("missing or ambiguous test_done symbol")
        probes = (ROOT / 'pairs.S').read_text().replace('SEED_VALUE', str(seed))
        if args.latency:
            probes += "\n" + (ROOT / "latency.S").read_text()
        fw.write_text(data.replace('test_done:', 'test_done:\n' + probes + '\n'))
    build_firmware(work)
    print(seed, 'ready', flush=True)


if __name__ == '__main__':
    from concurrent.futures import ThreadPoolExecutor
    parser = argparse.ArgumentParser()
    parser.add_argument('first', type=int)
    parser.add_argument('count', type=int)
    parser.add_argument('--instructions', type=int, default=1000)
    parser.add_argument('--jobs', type=int, default=8)
    parser.add_argument('--probes', action='store_true')
    parser.add_argument("--latency", action="store_true")
    args = parser.parse_args()
    if args.count < 1:
        parser.error("count must be positive")
    with ThreadPoolExecutor(args.jobs) as pool:
        list(pool.map(prepare, range(args.first, args.first + args.count)))
