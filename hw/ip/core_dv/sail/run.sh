#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Run test programs of core_dv on a core and on Sail, the official model of RISC-V, and compare
# every instruction (compare.py): with the core's cache off and on, and with memory stalls.
#   [RISCV=<prefix>] [SAIL_RISCV=<simulator>] hw/ip/core_dv/sail/run.sh kudu [unit test's build-dir]
# Needs the model that the core's unit test (rv_core_kudu/dv/run.sh) builds with the tracer, and its
# compiler. The programs are built with SAIL defined, which leaves out what Sail can't follow.
# SAIL_RISCV: sail_riscv_sim 0.17.1 (default: on the PATH), from the releases of
#   https://github.com/riscv/sail-riscv. Its trace format can change with the version.
set -u
usage() { sed -n '6,13s/^# \{0,1\}//p' "$0" >&2; exit 2; }
[ $# = 1 ] || [ $# = 2 ] || usage
core=$1
here=$(cd "$(dirname "$0")" && pwd)
ip=$(cd "$here/../.." && pwd)
case $core in
  kudu) base=0x80000000 trace=trace_kudu_core.log
        sources=("$ip/rv_core_kudu" "$ip/kudu_icache" "$ip/../vendor/microsoft_kudu") ;;
  *) usage ;;
esac
unit=${2:-$ip/../../build/rv-core-$core-tb}
model=$unit/obj0t/Vrv_core_${core}_tb
[ -x "$model" ] || { echo "No $model: run the unit test of rv_core_$core"; exit 1; }
model=$(realpath "$model")
newer=$(find "${sources[@]}" -name '*.sv' -newer "$model" | head -1)
[ -z "$newer" ] ||
  { echo "$newer is newer than the model: run the unit test of rv_core_$core"; exit 1; }
RISCV=${RISCV:-riscv64-unknown-elf}
command -v "$RISCV-gcc" > /dev/null || { echo "No $RISCV-gcc: set RISCV"; exit 1; }
sail=${SAIL_RISCV:-sail_riscv_sim}
version=$("$sail" --version 2>/dev/null) || { echo "No $sail: set SAIL_RISCV"; exit 1; }
[ "$version" = 0.17.1 ] || echo "Warning: Sail is $version, not 0.17.1"
build=$ip/../../build/sail-$core
rm -rf "$build"; mkdir -p "$build"; cd "$build" || exit 1

program() { # name: build it, and run it on Sail
  $RISCV-gcc -march=rv32im_zicsr_zifencei -mabi=ilp32 -nostdlib -Wl,-N,--build-id=none,-e,boot \
    -Wa,-mno-relax -DBOOT_PAGE_ONLY -DSAIL "-I$ip/rv_core_$core/dv" "-I$ip/core_dv" -Ttext=$base \
    -o "$1.elf" "$ip/core_dv/test_$1.S" > "$1-gcc.log" 2>&1 &&
    $RISCV-objcopy -O binary -j .text "$1.elf" "$1.bin" &&
    od -An -v -tx4 -w4 "$1.bin" > "$1.hex" || { cat "$1-gcc.log"; return 1; }
  # The programs end in an endless loop, so Sail always runs up to the limit.
  "$sail" --rv32 --config-override "$here/$core.json" --inst-limit 250000 --trace-instr \
    --trace-gpr --trace-mem --trace-exception "$1.elf" 2>&1 | grep -v '^mem\[X' > "$1-sail.log"
}
run() { # name, icache, stall
  local d=run-$1-c$2-s$3 r=PASS t; mkdir "$d"
  (cd "$d" && timeout 60 "$model" "+prog=../$1.hex" "+icache=$2" "+stall=$3" > log 2>&1
   [ $? != 124 ] || echo "ERROR: time limit" >> log)
  grep -q '^PASS' "$d/log" && ! grep -q 'ERROR\|%Error' "$d/log" || r=FAIL
  t=$(python3 "$here/compare.py" "$core" "$d/$trace" "$1-sail.log" 2>&1) || r=FAIL
  echo "$r  $1 cache=$2 stall=$3%: $t"
  [ $r = PASS ] || grep 'ERROR\|%Error\|FAIL' "$d/log" | head -5
}
programs=(zcb zbk minstret pmp)
for p in "${programs[@]}"; do program "$p" & done; wait
for p in "${programs[@]}"; do for c in 0 1; do for s in 0 40; do
  run "$p" "$c" "$s" > "res-$p-$c-$s" &
done; done; done; wait
cat res-*
[ "$(cat res-* | grep -c '^PASS')" = 16 ] && echo "ALL PASS" || { echo "SOMETHING FAILED"; exit 1; }
