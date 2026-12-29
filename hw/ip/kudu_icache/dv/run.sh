#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build and run every test of kudu_icache: lint, the cache alone, deliberate bugs in it, and the
# real Kudu core running programs through it.
#   [RISCV=<prefix>] [KUDU_SRC=<dir>] hw/ip/kudu_icache/dv/run.sh [build-dir]
# Needs the Pavona checkout next to this repository (../pavona), its Python venv, and the Verilator
# that Pavona's Bazel build makes (any Verilator simulation, once).
# RISCV: prefix of a bare-metal GCC for rv32imc (default riscv64-unknown-elf, on the PATH).
# KUDU_SRC: a checkout of Kudu, for its CoreMark sources only: the core itself is the vendored one.
#   Without it, the commit that hw/vendor/microsoft_kudu.lock.hjson names is cloned.
set -u
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
build=${1:-$repo/build/kudu-icache-tb}
RISCV=${RISCV:-riscv64-unknown-elf}
KUDU_SRC=${KUDU_SRC:-$repo/build/kudu-src}
command -v "$RISCV-gcc" > /dev/null || { echo "No $RISCV-gcc: set RISCV"; exit 1; }
if [ ! -d "$KUDU_SRC" ]; then
  rev=$(sed -n 's/^ *rev: *//p' "$repo/hw/vendor/microsoft_kudu.lock.hjson")
  git clone -q https://github.com/microsoft/cheriot-kudu.git "$KUDU_SRC" &&
    git -C "$KUDU_SRC" checkout -q "$rev" || exit 1
fi
K=$(cd "$KUDU_SRC" && pwd)
# Verilator and its compiler as in usb_ohci/dv/run.sh.
# PAVONA_OUTPUT_BASE skips asking Bazel (which waits while another Bazel command runs).
ob=${PAVONA_OUTPUT_BASE:-$(cd "$pavona" && ./bazelisk.sh info output_base 2>/dev/null)}
V=$(ls -d "$ob"/execroot/_main/bazel-out/k8-opt-exec-*/bin/third_party/verilator/copy_build_verilator/build_verilator | head -1)
[ -x "$V/bin/verilator" ] || { echo "No Verilator in Pavona's Bazel output: run a Verilator test there"; exit 1; }
llvm=$ob/external/+pavona_llvm+llvm_toolchain_llvm/bin
export PATH=$V/bin:$PATH VERILATOR_ROOT=$V/share/verilator
source "$pavona/.venv/bin/activate"
rm -rf "$build"; mkdir -p "$build/out"; build=$(cd "$build" && pwd); cd "$build" || exit 1; bad=0

fsoc() { # build folder, FuseSoC options...
  local b=$1; shift
  (cd "$pavona" && fusesoc --cores-root hw --cores-root "$repo/hw/vendor" --cores-root "$here/.." \
    run --build-root "$build/$b" "$@") > "$b.log" 2>&1
}
fsoc setup --setup --target=cache lowrisc:dv:kudu_icache_tb &&
  fsoc setup_sys --setup --target=sys lowrisc:dv:kudu_icache_tb || { tail setup*.log; exit 1; }
cache_vc=$(ls "$build"/setup/*/cache-verilator/*.vc); sys_vc=$(ls "$build"/setup_sys/*/sys-verilator/*.vc)

# Build a model from a FuseSoC file list: file list, build folder, options...
model() {
  local vc=$1 out=$2; shift 2
  (cd "$(dirname "$vc")" && verilator --cc --exe --build --no-timing --assert -O3 \
    "+incdir+$repo/util/verilator-assert" -f "$vc" "$@" \
    -MAKEFLAGS "CXX=$llvm/clang++ LINK=$llvm/clang++ AR=$llvm/llvm-ar" -Mdir "$build/$out") > "$out.log" 2>&1
}
UNCACHED="-GUncachedEn=1 -GUncachedBase=32'h3000"

mutant() { # name, python replace: old, new. The unit test must fail.
  mkdir -p mut
  python3 - "$here/../rtl/kudu_icache.sv" "mut/$1.sv" "$2" "$3" <<'P' || { echo "MUTANT $1: did not apply"; return; }
import sys
src,dst,a,b=sys.argv[1:]; s=open(src).read()
if s.count(a)!=1: sys.exit(1)
open(dst,'w').write(s.replace(a,b))
P
  # The same file list, with the changed file in place of the cache's.
  local vc=${cache_vc%.vc}-$1.vc why
  sed "s#^src/.*/rtl/kudu_icache\.sv#$build/mut/$1.sv#" "$cache_vc" > "$vc"
  grep -q "$build/mut/$1.sv" "$vc" || { echo "MUTANT $1: not in the file list"; return; }
  model "$vc" "mut_$1" -j 2 -Wno-fatal $UNCACHED "$here/tb_icache.cc" || { echo "MUTANT $1: did not build"; return; }
  for s in 1 2 3; do  # stale_fill shows up only every 500000 cycles or so
    timeout 60 "mut_$1/Vkudu_icache" $s 5000000 > "mut/$1.out" 2>&1 && continue
    # Only a failure that the test reports counts, not a usage error, a crash or a timeout.
    why=$(grep -hE 'FAIL|Assertion failed' "mut/$1.out" | head -1 | cut -c1-90)
    [ -n "$why" ] && echo "caught  $1: $why" || echo "MUTANT $1: did not report a failure"
    return
  done
  echo "MUTANT $1: NOT CAUGHT"
}

sw_build() {
  $RISCV-gcc -march=rv32im_zicsr_zifencei -mabi=ilp32 -nostdlib -Wl,--build-id=none -Ttext=0x80000000 -o test_icache.elf "$here/test_icache.S" &&
  $RISCV-objcopy -O binary -j .text test_icache.elf test_icache.bin
  local T=$K/sim/tests C=$K/sim/tests/csrc_rv32_coremark S=$K/sim/tests/coremark M="-march=rv32imc_zba_zbb_zbc_zbs_zicsr -mabi=ilp32"
  # CLOCKS_PER_SEC is only there to pass CoreMark's 10 s check; the score below uses the ticks.
  # The linker script names startup.o and vector.o, so they are made in this folder.
  $RISCV-gcc $M -c $C/startup.S $C/vector.S &&
  $RISCV-gcc $M -O3 -static -mcmodel=medany -nostartfiles -ffreestanding -nostdlib -fno-common -fno-builtin-printf -std=gnu99 -w \
    -DNDEBUG -DCOREMARK -DPERFORMANCE_RUN=1 -DITERATIONS=10 -DCLOCKS_PER_SEC=100000 -DUSE_MCYCLE_TICK '-DFLAGS_STR="-O3"' \
    -I$S -I$C -I$S/riscv32 -Wl,--build-id=none,--no-gc-sections,-e,_start -T$T/link_coremark_rv32_large.ld -o coremark.elf \
    $C/util.c $C/cstart.c $S/core_{main,list_join,matrix,util,state}.c $S/riscv32/core_portme.c $S/riscv32/ee_printf.c \
    startup.o vector.o -lgcc && $RISCV-objcopy -O binary -S coremark.elf coremark.bin
}

{ fsoc lint --target=lint lowrisc:ip:kudu_icache && ! grep -q '%Warning' lint.log && echo "lint: clean" > out/lint || echo "lint: FAIL" > out/lint; } &
model "$cache_vc" unit -j 2 -Wno-fatal $UNCACHED "$here/tb_icache.cc" & model "$sys_vc" sys1 -j 6 -Wno-fatal -GDCacheEn=1 "$here/tb_sys.cc" &
model "$sys_vc" sys0 -j 6 -Wno-fatal -GDCacheEn=0 "$here/tb_sys.cc" & sw_build > sw.log 2>&1 & wait
cat out/lint; grep -q FAIL out/lint && { bad=1; grep -A3 '%Warning\|%Error\|ERROR' lint.log | head -30; }
for f in unit/Vkudu_icache sys0/Vkudu_sys sys1/Vkudu_sys test_icache.bin coremark.bin; do
  [ -s $f ] || { echo "$f did not build (see $build/*.log)"; exit 1; }; done
{
mutant stale_fill      'entry_d[i].alloc = 1'"'"'b0;' 'entry_d[i].alloc = entry_d[i].alloc;' &
mutant hit_at_inval    '~inval_busy_q & ~inval_i & ~uncached_addr' '~inval_busy_q & ~uncached_addr' &
mutant hit_in_walk     'enable_i & ~inval_busy_q & ~inval_i' 'enable_i & ~inval_i' &
mutant uncached        '((core_addr_i & ~UncachedMask) == UncachedBase)' "((core_addr_i & ~UncachedMask) == 32'h1)" &
mutant cache_errors    '~(|entry_d[rsp_idx].err) & ~inval_i' '~inval_i' &
mutant first_word_err  'err[0]      = bus_err_i;' "err[0]      = 1'b0;" &
mutant deny_read       'hit | (&core_deny_i)' 'hit' &
mutant deny_second     'deny[1] ? 2'"'"'d2 : entry_q[req_idx]' 'deny[1] & 1'"'"'b0 ? 2'"'"'d2 : entry_q[req_idx]' &
mutant deny_direct     '({2{direct_rsp}} & core_deny_i)' "'0" &
mutant deny_queued     'err     = core_deny_i' "err     = '0" &
mutant reorder         "hit & (count_q == '0)" 'hit' &
mutant wrong_way       'way_match[0] ? data_rdata[0]' 'way_match[1] ? data_rdata[0]' &
mutant busy_late       "busy_o     = in_flight != '0" "busy_o     = count_q != '0" &
mutant bus_overrun     '(bus_cnt_q < BusCntW'"'"'(MaxBusReqs))' "(bus_cnt_q != '1)" &
wait
for s in 1 2 3 4 5 6; do ( timeout 90 unit/Vkudu_icache $s 1500000 > out/unit$s 2>&1; echo "unit seed $s: $(tail -1 out/unit$s)" ) & done; wait
} | sort | tee out/summary
grep -qE "NOT CAUGHT|did not|not in the|FAIL|unit seed.*[^S]$" <(grep -v ^caught out/summary) && bad=1
[ "$(grep -c ^caught out/summary)" = 14 ] || bad=1

t() { local o=out/r$BASHPID; MAXCYC=2000000 timeout 100 "$@" > $o 2>&1; echo "$? $(tail -1 $o)"; }
echo "-- fetch test (exit code first, 0 = pass)"
for a in "ideal" "adapter" "cache" "cache 3 2" "cache 6 3" "adapter 2 1 40" "cache 2 1 40" "cache 1 2 70"; do t sys0/Vkudu_sys test_icache.bin $a & done > out/dir; wait
sort -k2 out/dir; [ "$(grep -c '^0 ' out/dir)" = 8 ] || bad=1
echo "-- FENCE.I signal cut: must fail"
t sys0/Vkudu_sys test_icache.bin cache 1 1 0 noinval | tee out/neg; grep -q '^1 .*code [1-9]' out/neg || bad=1

echo "-- CoreMark, 10 iterations (CoreMark/MHz = 10^7 / ticks)"
cm() { local o=out/cm$1_$2_$3_$4; MAXCYC=20000000 timeout 200 sys$1/Vkudu_sys coremark.bin $2 $3 $4 > $o 2>&1
  local tk ok; tk=$(grep -a "Total ticks" $o | grep -oE "[0-9]+$"); ok=$(grep -aq "Correct operation validated" $o && echo valid || echo INVALID)
  printf "%-8s fetch latency %d, data latency %d, data cache %d: %5.2f CoreMark/MHz %s | %s\n" $2 $3 $4 $1 "$(awk "BEGIN{print 1e7/${tk:-1e12}}")" $ok "$(tail -1 $o | grep -oE 'hits.*words [0-9]+')"; }
{ cm 1 ideal 1 1 & cm 0 ideal 1 1 & for l in 1 2 4; do cm 0 adapter $l $l & cm 0 cache $l $l & done; wait; } | sort | tee out/coremark
grep -q INVALID out/coremark && bad=1
[ $bad = 0 ] && echo "ALL PASS" || { echo "SOMETHING FAILED"; exit 1; }
