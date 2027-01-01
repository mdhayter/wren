#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build and run the pin_keeper test with Verilator (--binary --timing).
#   [KEEPER=other.sv] hw/wren/dv/run.sh [build-dir]
# KEEPER is for trying the test on a changed pin_keeper.
# Needs the Pavona checkout next to this repository (../pavona) and the Verilator that Pavona's
# Bazel build makes (any Verilator simulation, once).
# Copied (and modified) from hw/ip/usb_ohci/dv/run.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
build=${1:-$repo/build/pin-keeper-tb}
keeper=${KEEPER:-$repo/hw/wren/rtl/pin_keeper.sv}
# PAVONA_OUTPUT_BASE skips asking Bazel (which waits while another Bazel command runs).
ob=${PAVONA_OUTPUT_BASE:-$(cd "$pavona" && ./bazelisk.sh info output_base 2>/dev/null)}
vdir=third_party/verilator/copy_build_verilator/build_verilator
V=$(ls -d "$ob"/execroot/_main/bazel-out/k8-opt-exec-*/bin/$vdir | head -1) || true
[ -x "$V/bin/verilator" ] || { echo "No Verilator in Pavona's Bazel output: run a Verilator test there"; exit 1; }
# That Verilator names Bazel's compiler wrapper by a path relative to Bazel's execroot; use the
# same toolchain's clang++ and llvm-ar directly.
llvm=$ob/external/+pavona_llvm+llvm_toolchain_llvm/bin
cxx=$llvm/clang++
export PATH=$V/bin:$PATH VERILATOR_ROOT=$V/share/verilator
mkdir -p "$build"
verilator --binary --timing --assert -j 0 --sched-zero-delay --timescale 1ns/1ns \
  -Wall -Wno-PROCASSINIT -Wno-DECLFILENAME \
  -MAKEFLAGS "CXX=$cxx LINK=$cxx AR=$llvm/llvm-ar" --top-module pin_keeper_tb \
  -Mdir "$build/obj" "$keeper" "$here/pin_keeper_tb.sv" > "$build/build.log" 2>&1 || {
  tail -40 "$build/build.log"; exit 1; }
"$build/obj/Vpin_keeper_tb" | tee "$build/run.log"
grep -q '^PASS' "$build/run.log"
