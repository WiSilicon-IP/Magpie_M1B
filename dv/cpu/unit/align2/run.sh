#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p build/p2/align2
verilator --lint-only -Wall rtl/p2/align2.v
verilator --cc --exe --build -j 2 -Wall --top-module align2 --Mdir build/p2/align2 \
  -CFLAGS '-std=c++17' rtl/p2/align2.v "$PWD/dv/cpu/unit/align2/test_align2.cpp"
build/p2/align2/Valign2
