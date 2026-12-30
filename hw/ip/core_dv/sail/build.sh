#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build Sail's RISC-V simulator with Smepmp and Zcmp, which no release has: a revision of
# https://github.com/riscv/sail-riscv with hw/vendor/patches/sail_riscv, which are based on pull
# requests there. Takes about ten minutes.
#   [SAIL=<path>] hw/ip/core_dv/sail/build.sh [build-dir]
# Needs git, CMake, a C++ compiler, GMP (libgmp-dev) and the network.
# SAIL: the Sail compiler (default sail, on the PATH), 0.20.3 or later: the binaries in
#   https://github.com/rems-project/sail/releases will do.
set -eu
revision=63268e3e764eba0fb5b2ae508a1ef15f25d35b33
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
build=${1:-$repo/build/sail}
sail=$(command -v "${SAIL:-sail}") || { echo "No Sail compiler: set SAIL"; exit 1; }
PATH=$(dirname "$sail"):$PATH  # it needs z3, which the binaries have next to it
[ ! -e "$build" ] || { echo "$build exists: remove it first"; exit 1; }
mkdir -p "$build"; build=$(cd "$build" && pwd)
git init -q "$build/src"; cd "$build/src"
git fetch -q --depth 1 https://github.com/riscv/sail-riscv.git "$revision"
git checkout -q FETCH_HEAD
git apply --index "$repo"/hw/vendor/patches/sail_riscv/*.patch
cmake -S . -B "$build/out" -DCMAKE_BUILD_TYPE=Release "-DSAIL_BIN=$sail" > "$build/cmake.log"
cmake --build "$build/out" -j "$(nproc)" --target sail_riscv_sim > "$build/build.log" 2>&1 ||
  { tail -20 "$build/build.log"; exit 1; }
echo "Built $build/out/c_emulator/sail_riscv_sim"
