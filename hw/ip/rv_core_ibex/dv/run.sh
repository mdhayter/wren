#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Run core_dv's test programs on Ibex (ibex_top) with Verilator, with the cache off and on, and with
# memory stalls. The model has a tracer, for core_dv/sail.
#   [RISCV=<prefix>] [PAVONA=<checkout>] hw/ip/rv_core_ibex/dv/run.sh [build-dir]
# Needs the Pavona checkout next to this repository (../pavona), its Python venv, and the Verilator
# that Pavona's Bazel build makes (any Verilator simulation, once).
# RISCV: prefix of a bare-metal GCC whose assembler knows Zcb and Zcmp, binutils 2.42 or later
#   (default riscv64-unknown-elf, on the PATH).
# PAVONA: another checkout to take Ibex from, one with the fixes that ../README.md names.
set -u
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
ibex=$(cd "${PAVONA:-$pavona}" && pwd) || exit 1
build=${1:-$repo/build/rv-core-ibex-tb}
RISCV=${RISCV:-riscv64-unknown-elf}
command -v "$RISCV-gcc" > /dev/null || { echo "No $RISCV-gcc: set RISCV"; exit 1; }
# Verilator and its compiler as in usb_ohci/dv/run.sh.
# PAVONA_OUTPUT_BASE skips asking Bazel (which waits while another Bazel command runs).
ob=${PAVONA_OUTPUT_BASE:-$(cd "$pavona" && ./bazelisk.sh info output_base 2>/dev/null)}
V=$(ls -d "$ob"/execroot/_main/bazel-out/k8-opt-exec-*/bin/third_party/verilator/copy_build_verilator/build_verilator | head -1)
[ -x "$V/bin/verilator" ] || { echo "No Verilator in Pavona's Bazel output: run a Verilator test there"; exit 1; }
llvm=$ob/external/+pavona_llvm+llvm_toolchain_llvm/bin
export PATH=$V/bin:$PATH VERILATOR_ROOT=$V/share/verilator
source "$pavona/.venv/bin/activate"
rm -rf "$build"; mkdir -p "$build"; build=$(cd "$build" && pwd); cd "$build" || exit 1

(cd "$ibex" && fusesoc --cores-root hw --cores-root "$here" run --build-root "$build/setup" \
  --setup --target=sim lowrisc:dv:rv_core_ibex_tb) > setup.log 2>&1 || { tail setup.log; exit 1; }
vc=$(ls "$build"/setup/*/sim-verilator/*.vc)
(cd "$(dirname "$vc")" && verilator --binary --timing --assert -j 0 -O3 --unroll-count 4 \
  "+incdir+$repo/util/verilator-assert" -f "$vc" -Wno-fatal --top-module rv_core_ibex_tb +define+RVFI \
  -MAKEFLAGS "CXX=$llvm/clang++ LINK=$llvm/clang++ AR=$llvm/llvm-ar OPT_FAST=-O1" -Mdir "$build/obj0t") > build.log 2>&1
[ -x obj0t/Vrv_core_ibex_tb ] || { echo "The model did not build"; grep -E '%Error|error:' build.log | head; exit 1; }

programs="pmp smepmp zcb zbk minstret zcmp"
for p in $programs; do
  "$RISCV-gcc" -march=rv32im_zicsr_zifencei -mabi=ilp32 -nostdlib -Wl,--build-id=none -Wa,-mno-relax \
    -DBOOT_PAGE_ONLY "-I$here" "-I$here/../../core_dv" -Ttext=0x80000000 -o "$p.elf" \
    "$here/../../core_dv/test_$p.S" && "$RISCV-objcopy" -O binary -j .text "$p.elf" "$p.bin" &&
    od -An -v -tx4 -w4 "$p.bin" > "$p.hex" || exit 1
done
run() { # cache, program, stall
  local d=run-$2-c$1-s$3; mkdir "$d"
  (cd "$d" && timeout 100 ../obj0t/Vrv_core_ibex_tb "+prog=../$2.hex" "+icache=$1" "+stall=$3" > log 2>&1
   grep -q '^PASS' log && ! grep -q 'ERROR\|%Error' log && r=PASS || r=FAIL
   echo "$r  $2 cache=$1 stall=$3%: $(sed -n 's/^.*program exit/exit/p' log)"
   [ "$r" = PASS ] || grep 'ERROR\|%Error\|FAIL' log | head -5)
}
for c in 0 1; do for p in $programs; do for s in 0 20 40 70; do
  run $c "$p" $s > "res-$p-$c-$s" &
done; done; done; wait
cat res-*
[ "$(cat res-* | grep -c '^PASS')" = 48 ] && echo "ALL PASS" || { echo "SOMETHING FAILED"; exit 1; }
