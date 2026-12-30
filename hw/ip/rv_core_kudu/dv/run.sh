#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Lint rv_core_kudu and run its unit test with Verilator: ten programs (test_block.S,
# test_halt.S and test_zcmp_debug.S here, kudu_icache's test_icache.S, and test_pmp.S,
# test_smepmp.S, test_zcb.S, test_zbk.S, test_minstret.S and test_zcmp.S in core_dv), with the bus
# pipeline off and on, the cache off and on, and with memory stalls. test_block.S, test_icache.S and
# test_halt.S also run on a model with Kudu's tracer, and each of its traces is checked against the
# program (check_trace.py). One model is without CrashDump, and one without HaltDoubleFault.
# kudu_pmp_tb.sv compares the PMP checker with Ibex's, for three granularities.
#   [RISCV=<prefix>] hw/ip/rv_core_kudu/dv/run.sh [build-dir]
# Needs the Pavona checkout next to this repository (../pavona), its Python venv, the Verilator that
# Pavona's Bazel build makes (any Verilator simulation, once), and util/regen.sh run once.
# RISCV: prefix of a bare-metal GCC whose assembler knows Zcb and Zcmp, binutils 2.42 or later
#   (default riscv64-unknown-elf, on the PATH).
set -u
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
build=${1:-$repo/build/rv-core-kudu-tb}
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
    --cores-root "$here/../../kudu_icache" --cores-root "$here/.." \
    run --build-root "$build/$b" "$@") > "$b.log" 2>&1
}
model() { # PipeLine, Verilator options, make options, CrashDump, HaltDoubleFault, directory suffix
  (cd "$(dirname "$vc")" && verilator --binary --timing --assert -j 6 -O3 \
    "+incdir+$repo/util/verilator-assert" -f "$vc" -Wno-fatal --top-module rv_core_kudu_tb \
    "+define+PIPELINE=$1" "+define+CRASH_DUMP=$4" "+define+HALT=$5" $2 \
    -MAKEFLAGS "CXX=$llvm/clang++ LINK=$llvm/clang++ AR=$llvm/llvm-ar $3" -Mdir "$build/obj$1${6:-}") > "build$1${6:-}.log" 2>&1
}
checker() { # PMP granularity: kudu_pmp against ibex_pmp
  verilator --binary --timing --assert -j 2 -O3 --top-module kudu_pmp_tb "-GGranularity=$1" \
    "+incdir+$pavona/hw/dv/sv/dv_utils" "$pavona/hw/vendor/lowrisc_ibex/rtl/ibex_pkg.sv" \
    "$pavona/hw/vendor/lowrisc_ibex/rtl/ibex_pmp.sv" "$here/../rtl/kudu_pmp.sv" "$here/kudu_pmp_tb.sv" \
    -Wno-fatal -MAKEFLAGS "CXX=$llvm/clang++ LINK=$llvm/clang++ AR=$llvm/llvm-ar" \
    -Mdir "$build/objpmp$1" > "buildpmp$1.log" 2>&1 && "objpmp$1/Vkudu_pmp_tb" > "pmp$1.log" 2>&1
  { grep -q '^PASS' "pmp$1.log" && ! grep -q 'ERROR\|%Error' "pmp$1.log" && r=PASS || r=FAIL
    echo "$r  kudu_pmp granularity=$1: $(grep vectors "pmp$1.log")"
    [ $r = PASS ] || grep -h 'ERROR\|%Error' "pmp$1.log" "buildpmp$1.log" | head -5; } > "res-checker-$1" 2>&1
}
program() { # source, name
  $RISCV-gcc -march=rv32im_zicsr_zifencei -mabi=ilp32 -nostdlib -Wl,--build-id=none -Wa,-mno-relax \
    -DBOOT_PAGE_ONLY "-I$here" "-I$here/../../core_dv" -Ttext=0x80000000 -o "$2.elf" "$1" && $RISCV-objcopy -O binary -j .text "$2.elf" "$2.bin" &&
    od -An -v -tx4 -w4 "$2.bin" > "$2.hex"
}
fsoc setup --setup --target=sim lowrisc:dv:rv_core_kudu_tb || { tail setup.log; exit 1; }
vc=$(ls "$build"/setup/*/sim-verilator/*.vc)
program "$here/test_block.S" block && program "$here/../../kudu_icache/dv/test_icache.S" icache &&
  program "$here/test_halt.S" halt && program "$here/../../core_dv/test_pmp.S" pmp &&
  program "$here/../../core_dv/test_smepmp.S" smepmp &&
  program "$here/../../core_dv/test_minstret.S" minstret &&
  program "$here/../../core_dv/test_zcb.S" zcb && program "$here/../../core_dv/test_zbk.S" zbk &&
  program "$here/../../core_dv/test_zcmp.S" zcmp &&
  program "$here/test_zcmp_debug.S" zcmp_debug || exit 1
# Lint without the PMP, as the parameters are by default, and with it.
{ fsoc lint --target=lint lowrisc:ip:rv_core_kudu && ! grep -q '%Warning' lint.log &&
  (cd "$build"/lint/*/lint-verilator && verilator --lint-only -f ./*.vc -GPMPEnable=1) >> lint.log 2>&1 &&
  ! grep -q '%Warning' lint.log && touch lint.ok; } &
# The tracer is one very large function: it compiles slowly, but without optimisation it runs 20 times
# slower.
model 0 "+define+RVFI --unroll-count 4" OPT_FAST=-O1 1 1 t & model 0 "" "" 1 1 & model 1 "" "" 1 1 & model 1 "" "" 0 1 n & model 1 "" "" 1 0 g &
for g in 0 1 2; do checker $g & done
wait
bad=0
[ -e lint.ok ] && echo "lint: clean" || { echo "lint: FAIL"; grep -E '%(Warning|Error)|ERROR' lint.log | head -20; bad=1; }
for p in 0 0t 1 1n 1g; do [ -x obj$p/Vrv_core_kudu_tb ] || {
  echo "PipeLine $p: did not build"; grep -E '%Error|error:' build$p.log | head; exit 1; }; done

run() { # PipeLine (0t: with the tracer, 1n: also without CrashDump, 1g: without HaltDoubleFault), program, icache, stall
  local d=run-$2-p$1-c$3-s$4 args=("+prog=../$2.hex" "+icache=$3" "+stall=$4") least=1000; mkdir "$d"
  [ "$2" != halt ] || { args+=(+halt=1); least=100; }  # a short program
  (cd "$d" && timeout 100 "../obj$1/Vrv_core_kudu_tb" "${args[@]}" > log 2>&1
   grep -q '^PASS' log && ! grep -q 'ERROR\|%Error' log && r=PASS || r=FAIL
   t="no trace"
    if [ $1 = 0t ]; then t=$(python3 "$here/check_trace.py" --start 80008080 --min $least "../$2.bin" trace_kudu_core.log 2>&1) || r=FAIL; fi
   echo "$r  $2 PipeLine=$1 cache=$3 stall=$4%: $(sed -n 's/^.*program exit/exit/p' log); $t"
   [ $r = PASS ] || grep 'ERROR\|%Error\|FAIL' log | head -5)
}
for p in 0 1; do for prog in block icache halt pmp smepmp zcb zbk minstret zcmp zcmp_debug; do for c in 0 1; do for s in 0 40; do
  run $p $prog $c $s > "res-$prog-$p-$c-$s" &
done; done; done; done
for prog in block icache halt; do for c in 0 1; do for s in 0 40; do
  run 0t $prog $c $s > "res-$prog-0t-$c-$s" &
done; done; done
for r in "1n block 1 40" "1n halt 1 40" "1g block 0 0" "1g block 1 40"; do
  # shellcheck disable=SC2086 # several arguments
  run $r > "res-${r// /-}" &
done; wait
cat res-*
[ "$(cat res-* | grep -c '^PASS')" = 99 ] || bad=1
[ $bad = 0 ] && echo "ALL PASS" || { echo "SOMETHING FAILED"; exit 1; }
