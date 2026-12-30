#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build Sail's RISC-V simulator with Smepmp and Zcmp, which no release has: a revision of
# https://github.com/riscv/sail-riscv with hw/vendor/patches/sail_riscv, which are based on pull
# requests there. Takes about ten minutes, and does nothing if the build is up to date.
#   [SAIL=<path>] hw/ip/core_dv/sail/build.sh [build-dir]
# Needs git, CMake, a C++ compiler, GMP (libgmp-dev), curl and the network.
# SAIL: the Sail compiler, 0.20.3 or later. Default: the x86-64 Linux binary of 0.20.3 from
#   https://github.com/rems-project/sail/releases, which is downloaded.
set -eu
revision=63268e3e764eba0fb5b2ae508a1ef15f25d35b33
compiler=https://github.com/rems-project/sail/releases/download/0.20.3-binary/sail-Linux-x86_64.tar.gz
compiler_sha256=8d7cd75624ece407d7001ad32905a13ae111d5cc1a055404f21510e113207e3f
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
build=${1:-$repo/build/sail}
patches=("$repo"/hw/vendor/patches/sail_riscv/*.patch)
if [ -n "${SAIL:-}" ]; then
  sail=$(command -v "$SAIL") || { echo "No Sail compiler $SAIL"; exit 1; }
  sail=$(realpath "$sail")
fi
made_from=$(cat "$here/build.sh" "${patches[@]}" | sha256sum)
mkdir -p "$(dirname "$build")"
exec 9> "$build.lock"
flock -n 9 || { echo "Another build.sh is at work there: waiting for it"; flock 9; }
if [ -e "$build" ]; then
  [ -e "$build/made-by-build-sh" ] || { echo "$build exists and isn't from build.sh"; exit 1; }
  if [ "$(cat "$build/made-from" 2> /dev/null)" = "$made_from" ]; then
    echo "Up to date: $build/out/c_emulator/sail_riscv_sim"; exit 0
  fi
  rm -rf "$build"
fi
mkdir -p "$build"; build=$(cd "$build" && pwd); touch "$build/made-by-build-sh"
if [ -z "${SAIL:-}" ]; then
  curl -fsSL -o "$build/compiler.tar.gz" "$compiler"
  echo "$compiler_sha256  $build/compiler.tar.gz" | sha256sum -c --quiet
  mkdir "$build/compiler"; tar -xzf "$build/compiler.tar.gz" -C "$build/compiler"
  sail=$build/compiler/sail/bin/sail
fi
PATH=$(dirname "$sail"):$PATH  # it needs z3, which the binaries have next to it
git init -q "$build/src"; cd "$build/src"
git fetch -q --depth 1 https://github.com/riscv/sail-riscv.git "$revision"
git checkout -q FETCH_HEAD
git apply --index "${patches[@]}"
cmake -S . -B "$build/out" -DCMAKE_BUILD_TYPE=Release "-DSAIL_BIN=$sail" > "$build/cmake.log"
cmake --build "$build/out" -j "$(nproc)" --target sail_riscv_sim > "$build/build.log" 2>&1 ||
  { tail -20 "$build/build.log"; exit 1; }
echo "$made_from" > "$build/made-from"
echo "Built $build/out/c_emulator/sail_riscv_sim"
