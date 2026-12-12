#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""bin2hex.py IN.bin OUT.hex -- raw binary to 32-bit little-endian words,
one hex word per line, for Verilog $readmemh into the SoC ROM model."""
import sys
from pathlib import Path

data = Path(sys.argv[1]).read_bytes()
data += bytes((-len(data)) % 4)
if len(data) > 16 * 1024:
    sys.exit(f"bin2hex: image is {len(data)} bytes, ROM is 16 KB")
Path(sys.argv[2]).write_text(
    "".join(f"{int.from_bytes(data[i:i + 4], 'little'):08x}\n" for i in range(0, len(data), 4)))
