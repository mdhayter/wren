#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Generate hw/vendor/vexiiriscv/VexiiRiscv.v with SpinalHDL; see usage below.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: util/gen-vexiiriscv.sh [--check] [-o dir] [-s checkout] [-- more generator options...]
  --check      only compare the new netlist with the one in the output directory
  -o dir       the output directory (default hw/vendor/vexiiriscv)
  -s checkout  use this VexiiRiscv checkout as it is, for work on the core
Without -s it fetches VexiiRiscv from GitHub into build/vexiiriscv and applies the patches in
hw/vendor/patches/vexiiriscv. That directory is the script's own: changes in it are lost.
Needs git, sbt, a JDK (tested with 21) and the network. It takes about a minute, and longer when
sbt has to download libraries.
EOF
}

# Update the table in hw/vendor/vexiiriscv/README.md with it.
url=https://github.com/SpinalHDL/VexiiRiscv.git
commit=35f7fa220e9337279d3bb30486b5a8fd0690d425

repo=$(cd "$(dirname "$0")/.." && pwd)
out=$repo/hw/vendor/vexiiriscv
src=
check=0
while [ $# -gt 0 ]; do
  case $1 in
    --check) check=1 ;;
    -o | -s)
      [ -n "${2:-}" ] || { usage >&2; exit 2; }
      if [ "$1" = -o ]; then out=$2; else src=$2; fi
      shift
      ;;
    -h | --help) usage; exit 0 ;;
    --) shift; break ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done

# First of all, the tools. javac, because a JRE isn't enough; run it, because it can be a stub.
missing=()
command -v git > /dev/null || missing+=(git)
command -v sbt > /dev/null || missing+=(sbt)
if ! java -version > /dev/null 2>&1 || ! javac -version > /dev/null 2>&1; then
  missing+=("a JDK (java and javac)")
fi
if [ ${#missing[@]} -gt 0 ]; then
  printf 'Not found: %s\n' "${missing[@]}" >&2
  exit 1
fi
if [ $check = 1 ] && [ ! -s "$out/VexiiRiscv.v" ]; then
  echo "Nothing to compare with: no $out/VexiiRiscv.v" >&2
  exit 1
fi

args=(
  # RV32IMC with Zcb, Zcmp and the ratified bit manipulation extensions, machine and user mode, PMP
  --xlen 32 --with-isa "m,c,zcb,zcmp,zba,zbb,zbc,zbs,zbkb,zbkx,u" --performance-counters 2
  --pmp-size 16 --pmp-granularity 4 --with-hart-id-input
  # Smepmp, and the PMP after reset, as in hw/wren/top/rtl/ibex_pmp_reset_pkg.sv.tpl: only the first
  # 2 KiB of ROM (code and constants) and the peripherals. All locked, but with RLB, so software can
  # change them.
  --pmp-smepmp --pmp-reset-mseccfg 6
  --pmp-reset "id=2,cfg=9d,address=20ff"
  --pmp-reset "id=10,cfg=00,address=10000000"
  --pmp-reset "id=11,cfg=8b,address=14000000"
  # The debug port, which rv_core_vexii connects to rv_dm, and four hardware breakpoints as on Ibex
  --debug-privileged --debug-triggers 4
  # Outputs for rstmgr's crash dump. rv_core_vexii also needs them to see a double fault, so they
  # are in the netlist even if its parameter CrashDump is off.
  --with-crash-dump
  # Two instructions at a time, with branch prediction and a second ALU in each lane
  --dual-issue --with-btb --with-gshare --with-ras --with-late-alu
  --allow-bypass-from 0 --lsu-fork-at 1
  # Reset clears the predictors, which takes 4096 cycles. Otherwise the first fetches after a warm reset
  # can go to branch targets from before it, in memory that software hasn't enabled yet (flash, in the ROM).
  --with-boot-mem-init
  # Instruction cache: 4 KiB in 2 ways, lines of 32 bytes, two lines in flight, next-line prefetch.
  # rv_core_vexii has the line size and the lines in flight too.
  --with-fetch-l1 --fetch-l1-sets 64 --fetch-l1-ways 2 --fetch-l1-line-size 32
  --fetch-l1-refill-count 2 --fetch-l1-hardware-prefetch nl
  # The Wren tops' memory map. The first fetch is at 0x80 in ROM.
  # - ROM, SRAM, flash: allow execution.
  # - Debug module's memory: no execution (the core never fetches from it: rv_core_vexii does).
  # - The rest, all peripherals: no execution.
  # exe=1 allows execution. main=1 is for ordinary memory: a load may go to the bus before it is certain
  # to execute, for example after a predicted branch. With main=0 it waits until it is certain, because
  # reading a register can have side effects. An access outside all regions is an access fault.
  --reset-vector $((0x8080))
  --region "base=8000,size=8000,main=1,exe=1"
  --region "base=10000000,size=20000,main=1,exe=1"
  --region "base=20000000,size=10000,main=1,exe=1"
  --region "base=10000,size=1000,main=0,exe=0"
  --region "base=40000000,size=10000000,main=0,exe=0"
  "$@"
)

if [ -n "$src" ]; then
  src=$(cd "$src" && pwd)
else
  src=$repo/build/vexiiriscv
  echo "Fetching VexiiRiscv ${commit:0:8} into $src"
  git init -q "$src"
  git -C "$src" cat-file -e "$commit^{commit}" 2> /dev/null ||
    git -C "$src" fetch -q --depth 1 "$url" "$commit"
  git -C "$src" checkout -q --force --detach "$commit"
  git -C "$src" clean -fdq
  git -C "$src" submodule --quiet update --init --force --depth 1 ext/SpinalHDL ext/rvls
  git -C "$src" apply --whitespace=nowarn "$repo"/hw/vendor/patches/vexiiriscv/*.patch
fi

tmp=$(mktemp -d)
echo "Generating; log: $tmp/log"
rm -f "$src/VexiiRiscv.v"  # so that an old one can't pass for the new one
(cd "$src" && sbt -batch "Test/runMain vexiiriscv.Generate ${args[*]}") > "$tmp/log" 2>&1 || {
  tail -20 "$tmp/log"
  echo "Failed: $tmp/log" >&2
  exit 1
}
[ -s "$src/VexiiRiscv.v" ] || { echo "The generator made no netlist: $tmp/log" >&2; exit 1; }
# Without the checkout's commit, which says nothing about the patches, and without the marks for
# VexiiRiscv's own simulator, which would only slow ours down.
sed '/^\/\/ Git hash/d; s| */\* verilator public \*/||' "$src/VexiiRiscv.v" > "$tmp/VexiiRiscv.v"
rm "$src/VexiiRiscv.v"

if [ $check = 1 ]; then
  if ! cmp "$tmp/VexiiRiscv.v" "$out/VexiiRiscv.v"; then
    echo "$out/VexiiRiscv.v isn't what this script makes; the new one is $tmp/VexiiRiscv.v" >&2
    exit 1
  fi
  echo "$out/VexiiRiscv.v is up to date"
else
  mkdir -p "$out"
  cp "$tmp/VexiiRiscv.v" "$out/VexiiRiscv.v"
  echo "Wrote $out/VexiiRiscv.v"
fi
rm -r "$tmp"
