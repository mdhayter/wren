#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Run rom_test.S in the Verilator model of the whole top. It needs no Pavona software, so it is the
# first thing to run after a change of the core or the crossbar.
#   [RISCV=<prefix>] hw/top_cactuswren/dv/rom_test/run.sh [build-dir]
# Needs the model: bazelisk build --config=kudu @pavona_pavona//hw:verilator
# RISCV: prefix of a bare-metal GCC (default riscv64-unknown-elf, on the PATH).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
build=${1:-$repo/build/rom-test}
RISCV=${RISCV:-riscv64-unknown-elf}
sim=$(ls -t "$repo"/bazel-out/*/bin/external/pavona_pavona+/hw/build.verilator_real/lowrisc_dv_top_cactuswren_*/sim-verilator/Vchip_sim_tb \
  2> /dev/null | head -1) || true
[ -n "$sim" ] || { echo "No model: bazelisk build --config=kudu @pavona_pavona//hw:verilator"; exit 1; }
rm -rf "$build"; mkdir -p "$build"; cd "$build"
"$RISCV-gcc" -march=rv32im_zicsr_zifencei -mabi=ilp32 -nostdlib -Wl,--build-id=none -Ttext=0x8000 \
  -o rom.elf "$here/rom_test.S"
"$RISCV-objcopy" -O binary -j .text rom.elf rom.bin
od -An -v -tx4 -w4 rom.bin | awk '{printf "@%06X %s\n", NR-1, $1}' > rom.vmem
timeout 300 "$sim" --meminit=rom0,"$build/rom.vmem" --term-after-cycles=60000 > log 2>&1 || true
grep -E "TEST|%Error" log || true
[ -s trace_kudu_core.log ] || { echo "FAIL: no instruction trace"; exit 1; }
trace=$(python3 "$here/../../../ip/rv_core_kudu/dv/check_trace.py" rom.bin trace_kudu_core.log 8000 2>&1) ||
  { echo "FAIL: trace: $trace"; exit 1; }
echo "trace: $trace"
grep -q "TEST PASSED" log || { echo "FAIL (see $build)"; exit 1; }
echo PASS
