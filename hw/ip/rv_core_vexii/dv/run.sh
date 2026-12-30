#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Lint rv_core_vexii and run its unit test with Verilator: eleven programs (test_block.S,
# test_icache.S, test_reset.S, test_debug.S and test_halt.S here, test_pmp.S, test_smepmp.S,
# test_zcb.S, test_zbk.S, test_minstret.S and test_zcmp.S in core_dv), with the bus pipeline off and
# on, and with memory stalls. One model is without CrashDump, one without HaltDoubleFault,
# and one, for core_dv/sail, with a tracer (vexii_tracer.sv).
#   [RISCV=<prefix>] hw/ip/rv_core_vexii/dv/run.sh [build-dir]
# Needs the Pavona checkout next to this repository (../pavona), its Python venv, the Verilator that
# Pavona's Bazel build makes (any Verilator simulation, once), and util/regen.sh run once.
# RISCV: prefix of a bare-metal GCC whose assembler knows Zcb and Zcmp, binutils 2.42 or later
#   (default riscv64-unknown-elf, on the PATH).
set -u
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
build=${1:-$repo/build/rv-core-vexii-tb}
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

fsoc() { # build folder, FuseSoC options...
  local b=$1; shift
  (cd "$pavona" && fusesoc --cores-root hw --cores-root "$repo/hw/vendor" \
    --cores-root "$here/../../rv_core_kudu/dv" --cores-root "$here/.." \
    run --build-root "$build/$b" "$@") > "$b.log" 2>&1
}
model() { # PipeLine, CrashDump, HaltDoubleFault, directory suffix, C++ options, more options
  (cd "$(dirname "$vc")" && verilator --binary --timing --assert -j 6 -O3 \
    "+incdir+$repo/util/verilator-assert" -f "$vc" -Wno-fatal --top-module rv_core_vexii_tb \
    "+define+PIPELINE=$1" "+define+CRASH_DUMP=$2" "+define+HALT=$3" ${6:-} \
    -MAKEFLAGS "CXX=$llvm/clang++ LINK=$llvm/clang++ AR=$llvm/llvm-ar ${5:-}" -Mdir "$build/obj$1${4:-}") > "build$1${4:-}.log" 2>&1
}
program() { # source, name
  $RISCV-gcc -march=rv32im_zicsr_zifencei_zba_zbb_zbkb_zbkx -mabi=ilp32 -nostdlib -Wl,--build-id=none \
    "-I$here" "-I$here/../../core_dv" -Ttext=0x10000000 -o "$2.elf" "$1" && $RISCV-objcopy -O binary -j .text "$2.elf" "$2.bin" &&
    od -An -v -tx4 -w4 "$2.bin" > "$2.hex"
}
fsoc setup --setup --target=sim lowrisc:dv:rv_core_vexii_tb || { tail setup.log; exit 1; }
vc=$(ls "$build"/setup/*/sim-verilator/*.vc)
program "$here/test_block.S" block && program "$here/test_icache.S" icache && program "$here/test_reset.S" reset &&
  program "$here/test_debug.S" debug && program "$here/test_halt.S" halt &&
  program "$here/../../core_dv/test_minstret.S" minstret &&
  program "$here/../../core_dv/test_pmp.S" pmp && program "$here/../../core_dv/test_smepmp.S" smepmp &&
  program "$here/../../core_dv/test_zcb.S" zcb && program "$here/../../core_dv/test_zbk.S" zbk &&
  program "$here/../../core_dv/test_zcmp.S" zcmp || exit 1
{ fsoc lint --target=lint lowrisc:ip:rv_core_vexii && ! grep -q '%Warning' lint.log && touch lint.ok; } &
model 0 1 1 & model 0 1 1 t OPT_FAST=-O1 +define+TRACE & model 1 1 1 & model 1 0 1 n & model 1 1 0 g &
wait
bad=0
[ -e lint.ok ] && echo "lint: clean" || { echo "lint: FAIL"; grep -E '%(Warning|Error)|ERROR' lint.log | head -20; bad=1; }
for p in 0 0t 1 1n 1g; do [ -x obj$p/Vrv_core_vexii_tb ] || {
  echo "PipeLine $p: did not build"; grep -E '%Error|error:' build$p.log | head; exit 1; }; done

run() { # PipeLine (1n: also without CrashDump, 1g: without HaltDoubleFault), program, stall
  local d=run-$2-p$1-s$3 args=("+prog=../$2.hex" "+stall=$3"); mkdir "$d"
  [ "$2" != debug ] || args+=(+debug=1)
  [ "$2" != halt ] || args+=(+halt=1)
  (cd "$d" && timeout 100 "../obj$1/Vrv_core_vexii_tb" "${args[@]}" > log 2>&1
   grep -q '^PASS' log && ! grep -q 'ERROR\|%Error' log && r=PASS || r=FAIL
   echo "$r  $2 PipeLine=$1 stall=$3%: $(sed -n 's/^.*program exit/exit/p' log)"
   [ $r = PASS ] || grep 'ERROR\|%Error\|FAIL' log | head -5)
}
for p in 0 1; do for prog in block icache reset debug halt pmp smepmp zcb zbk minstret zcmp; do for s in 0 20 40 70; do
  run $p $prog $s > "res-$prog-$p-$s" &
done; done; done
for r in "1n block 40" "1n halt 40" "1g block 0" "1g block 40"; do
  # shellcheck disable=SC2086 # several arguments
  run $r > "res-${r// /-}" &
done; wait
cat res-*
[ "$(cat res-* | grep -c '^PASS')" = 92 ] || bad=1
[ $bad = 0 ] && echo "ALL PASS" || { echo "SOMETHING FAILED"; exit 1; }
