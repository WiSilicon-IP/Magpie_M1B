#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
from pathlib import Path
import os, shutil, sys
root = Path(__file__).resolve().parents[4]
source = Path(os.environ.get('RISCVDV_SOURCE', str(Path.home() / 'project/tools/src/riscv-dv')))  # riscv-dv checkout
work = Path(os.environ.get('RISCVDV_WORK', str(root / 'build/riscvdv')))
gen = work / 'generator'
if not (source / 'run.py').exists():
    raise SystemExit(f'Generator missing: {source}')
if not gen.exists():
    shutil.copytree(source, gen, ignore=shutil.ignore_patterns('.git', '__pycache__'))
for name in ('testlist.yaml', 'riscv_core_setting.sv'):
    shutil.copy2(Path(__file__).parent / 'config' / name, gen / 'target/rv32imc' / name)
shutil.copy2(Path(__file__).parent / 'config/riscv_core_setting.py', gen / 'pygen/pygen_src/target/rv32imc/riscv_core_setting.py')
p = gen / 'pygen/pygen_src/isa/riscv_instr.py'
s = p.read_text().replace('from imp import reload', 'from importlib import reload')
for category in ('SYNCH', 'CSR'):
    s = s.replace(f'cls.basic_instr.append(cls.instr_category["{category}"])', f'cls.basic_instr.extend(cls.instr_category["{category}"])')
p.write_text(s)
b = work / 'bin'
b.mkdir(parents=True, exist_ok=True)
(b / 'python3').unlink(missing_ok=True)
(b / 'python3').symlink_to(sys.executable)
