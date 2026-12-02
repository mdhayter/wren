#!/bin/bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build and run the usb_ulpi_fs_serial test with Verilator (--binary --timing).
#   hw/ip/usb_ulpi_fs_serial/dv/run.sh [build-dir]
# It runs the test twice: in the device role and in the host role (Host=1, DropTxEcho=1).
# Needs a Pavona checkout next to this repository (../pavona), its Python venv, and the
# Verilator that Pavona's Bazel build makes (bazel build @pavona_pavona//hw:verilator_real
# or any Verilator simulation, once).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
build=${1:-$repo/build/ulpi-tb}
# PAVONA_OUTPUT_BASE skips asking Bazel (which waits while another Bazel command runs).
ob=${PAVONA_OUTPUT_BASE:-$(cd "$pavona" && ./bazelisk.sh info output_base 2>/dev/null)}
vdir=third_party/verilator/copy_build_verilator/build_verilator
V=$(ls -d "$ob"/execroot/_main/bazel-out/k8-opt-exec-*/bin/$vdir | head -1)
# That Verilator names Bazel's compiler wrapper by a path relative to Bazel's execroot; use the
# same toolchain's clang++ and llvm-ar directly.
llvm=$ob/external/+pavona_llvm+llvm_toolchain_llvm/bin
cxx=$llvm/clang++
export PATH=$V/bin:$PATH VERILATOR_ROOT=$V/share/verilator
source "$pavona/.venv/bin/activate"
rm -rf "$build"
mkdir -p "$build"
(cd "$pavona" && fusesoc --cores-root hw --cores-root "$repo/hw" run --build-root "$build/fusesoc" \
  --setup --target=sim lowrisc:dv:usb_ulpi_fs_serial_tb) > "$build/setup.log" 2>&1
vc=$(ls "$build"/fusesoc/*/sim-verilator/*.vc)
cd "$(dirname "$vc")"
for role in device host; do
  host=$([[ $role == host ]] && echo 1 || echo 0)
  verilator --binary --timing -j 0 -f "$vc" -GHost=$host \
    -MAKEFLAGS "CXX=$cxx LINK=$cxx AR=$llvm/llvm-ar" -Wno-fatal --top-module usb_ulpi_fs_serial_tb \
    -Mdir "$build/obj-$role" > "$build/build-$role.log" 2>&1 || {
    tail -40 "$build/build-$role.log"; exit 1; }
  "$build/obj-$role/Vusb_ulpi_fs_serial_tb" | tee "$build/run-$role.log"
  grep -q '^PASS' "$build/run-$role.log"
done
