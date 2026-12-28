#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build and run the usb_ohci unit test with Verilator (--binary --timing), once per netlist
# usb_ohci picks from (NumPorts:PhyClkMhz): 1:60, 2:60, 1:48 and 2:48, or the CONFIGS given.
#   [CONFIGS="1:60 1:48"] hw/ip/usb_ohci/dv/run.sh [build-dir]
# Needs the Pavona checkout next to this repository (../pavona), its Python venv, and the
# Verilator that Pavona's Bazel build makes (any Verilator simulation, once).
# Copied (and modified) from hw/vendor/usb_ulpi_fs_serial/dv/run.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
build=${1:-$repo/build/usb-ohci-tb}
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
source "$pavona/.venv/bin/activate"
rm -rf "$build"
mkdir -p "$build"
(cd "$pavona" && fusesoc --cores-root hw --cores-root "$repo/hw/vendor" --cores-root "$here/.." \
  run --build-root "$build/fusesoc" --setup --target=sim lowrisc:dv:usb_ohci_tb) \
  > "$build/setup.log" 2>&1
vc=$(ls "$build"/fusesoc/*/sim-verilator/*.vc)
cd "$(dirname "$vc")"
for cfg in ${CONFIGS:-1:60 2:60 1:48 2:48}; do
  ports=${cfg%:*}; mhz=${cfg#*:}; n=p${ports}f$mhz
  verilator --binary --timing --assert -j 0 \
    "+incdir+$repo/util/verilator-assert" -f "$vc" -GNumPorts=$ports -GPhyClkMhz=$mhz \
    -MAKEFLAGS "CXX=$cxx LINK=$cxx AR=$llvm/llvm-ar" -Wno-fatal --top-module usb_ohci_tb \
    -Mdir "$build/obj-$n" > "$build/build-$n.log" 2>&1 || {
    tail -40 "$build/build-$n.log"; exit 1; }
  "$build/obj-$n/Vusb_ohci_tb" | tee "$build/run-$n.log"
  grep -q '^PASS' "$build/run-$n.log"
done
