#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build spike_trace (spike_trace.cc), with a revision of Spike from
# https://github.com/riscv-software-src/riscv-isa-sim and hw/vendor/patches/spike. Takes about ten
# minutes of processor time, so one minute with 16 processors. Does nothing if the build is up to
# date, and builds only spike_trace again if only that changed.
#   hw/ip/core_dv/spike/build.sh [build-dir]
# Needs git, make, a C++20 compiler, dtc (device-tree-compiler) and the network.
set -eu
revision=7d673bdd2582a39e39d128167c80d0e068124f5d
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
build=${1:-$repo/build/spike}
patches=("$repo"/hw/vendor/patches/spike/*.patch)
libraries=(libriscv.a libdisasm.a libsoftfloat.a libfesvr.a libfdt.a)
made_from=$(cat "${patches[@]}" <(echo "$revision") | sha256sum)
mkdir -p "$(dirname "$build")"
exec 9> "$build.lock"
flock -n 9 || { echo "Another build.sh is at work there: waiting for it"; flock 9; }
if [ -e "$build" ] && [ ! -e "$build/made-by-build-sh" ]; then
  echo "$build exists and isn't from build.sh"; exit 1
fi
if [ "$(cat "$build/made-from" 2> /dev/null)" != "$made_from" ]; then
  rm -rf "$build"
  mkdir -p "$build/out"; touch "$build/made-by-build-sh"
  git init -q "$build/src"
  git -C "$build/src" fetch -q --depth 1 https://github.com/riscv-software-src/riscv-isa-sim.git \
    "$revision"
  git -C "$build/src" checkout -q FETCH_HEAD
  git -C "$build/src" submodule --quiet update --init --depth 1 berkeley-softfloat-3
  git -C "$build/src" apply --index "${patches[@]}"
  # Without debug information the libraries are much smaller.
  (cd "$build/out" && ../src/configure CFLAGS="-O2 -g0" CXXFLAGS="-O2 -g0") \
    > "$build/configure.log" 2>&1 || { tail -20 "$build/configure.log"; exit 1; }
  make -C "$build/out" -j "$(nproc)" "${libraries[@]}" > "$build/build.log" 2>&1 ||
    { tail -20 "$build/build.log"; exit 1; }
  echo "$made_from" > "$build/made-from"
fi
if [ "$build/spike_trace" -nt "$here/spike_trace.cc" ] &&
   [ "$build/spike_trace" -nt "$build/made-from" ]; then
  echo "Up to date: $build/spike_trace"; exit 0
fi
src=$build/src
# Not src/fesvr: its syscall.h would be taken for the system's.
"${CXX:-g++}" -std=c++20 -O2 -Wall -I"$build/out" -isystem "$src" -isystem "$src/riscv" \
  -isystem "$src/softfloat" -isystem "$src/fdt" -isystem "$src/disasm" -o "$build/spike_trace" \
  "$here/spike_trace.cc" "${libraries[@]/#/$build/out/}" -lpthread -ldl
echo "Built $build/spike_trace"
