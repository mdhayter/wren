#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build QCVEngine, TestRIG's program generator, for run.py --testrig: a revision of
# https://github.com/CTSRD-CHERI/QuickCheckVEngine with hw/vendor/patches/testrig. Takes about two
# minutes, and does nothing if the build is up to date.
#   hw/ip/core_dv/sail/build-testrig.sh [build-dir]
# Needs git, GHC, cabal (cabal-install) and the network, from which cabal takes Haskell libraries.
set -eu
revision=5e15965a819ca1be9f14d2e8e319e98fd89a557f
libraries=2026-12-30T00:00:00Z  # as they were then
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
build=${1:-$repo/build/testrig}
patches=("$repo"/hw/vendor/patches/testrig/*.patch)
command -v cabal > /dev/null || { echo "No cabal"; exit 1; }
made_from=$(cat "$here/build-testrig.sh" "${patches[@]}" | sha256sum)
mkdir -p "$(dirname "$build")"
exec 9> "$build.lock"
flock -n 9 || { echo "Another build-testrig.sh is at work there: waiting for it"; flock 9; }
if [ -e "$build" ]; then
  [ -e "$build/made-by-build-sh" ] ||
    { echo "$build exists and isn't from build-testrig.sh"; exit 1; }
  if [ "$(cat "$build/made-from" 2> /dev/null)" = "$made_from" ]; then
    echo "Up to date: $build/QCVEngine"; exit 0
  fi
  rm -rf "$build"
fi
mkdir -p "$build"; build=$(cd "$build" && pwd); touch "$build/made-by-build-sh"
git init -q "$build/src"; cd "$build/src"
git fetch -q --depth 1 https://github.com/CTSRD-CHERI/QuickCheckVEngine.git "$revision"
git checkout -q FETCH_HEAD
git apply --index "${patches[@]}"
export CABAL_DIR=$build/cabal
{ cabal update && cabal build "--index-state=$libraries" -j; } > "$build/build.log" 2>&1 ||
  { tail -20 "$build/build.log"; exit 1; }
cp "$(cabal list-bin "--index-state=$libraries" QCVEngine)" "$build/QCVEngine"
echo "$made_from" > "$build/made-from"
echo "Built $build/QCVEngine"
