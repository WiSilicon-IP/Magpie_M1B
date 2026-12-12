#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p build/p2/fetch64
verilator --cc --exe --build -j 2 -Wall --top-module m1b_fetch64 --Mdir build/p2/fetch64 \
  -CFLAGS '-std=c++17' rtl/p2/align2.v rtl/p2/m1b_fetch64.v "$PWD/dv/cpu/unit/fetch64/test.cpp"
build/p2/fetch64/Vm1b_fetch64
