#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# All checks of the cores that need no chip, for after a change to a core: the unit test
# (rv_core_<core>/dv/run.sh), then the comparison with Sail (sail/run.py) on the test programs and
# on random ones, our own and those of TestRIG's generator.
#   [RISCV=<prefix>] [PAVONA=<checkout>] hw/ip/core_dv/check.sh [--minutes N] [ibex|kudu|vexii]...
# Default: all three cores, and the same random programs each time, 32 of each kind.
# --minutes: new random programs, for N minutes for each core and kind.
# Builds Sail's simulator first, if there is none or its patches changed (sail/build.sh), unless
# SAIL_RISCV names one, and TestRIG's generator in the same way (sail/build-testrig.sh), unless
# QCVENGINE names one. Without cabal the programs from TestRIG are left out. Output is in
# build/check.
# RISCV, PAVONA and what else it needs: see rv_core_<core>/dv/run.sh. Ibex fails unless PAVONA
# names a checkout with the fixes that rv_core_ibex/README.md lists.
set -u
ip=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$ip/../.." && pwd)
random=() cores=()
while [ $# -gt 0 ]; do
  case $1 in
    --minutes)
      [[ ${2:-} =~ ^[1-9][0-9]*$ ]] || { echo "--minutes needs a whole number from 1 on"; exit 1; }
      random=(--minutes "$2"); shift ;;
    ibex | kudu | vexii) cores+=("$1") ;;
    *) echo "Unknown argument $1: see the top of $0"; exit 1 ;;
  esac
  shift
done
[ ${#cores[@]} -gt 0 ] || cores=(ibex kudu vexii)
[ -n "${SAIL_RISCV:-}" ] || "$ip/core_dv/sail/build.sh" || exit 1
testrig=1
if [ -z "${QCVENGINE:-}" ]; then
  if command -v cabal > /dev/null; then "$ip/core_dv/sail/build-testrig.sh" || exit 1
  else testrig=0; fi
fi
source "$repo/../pavona/.venv/bin/activate" || exit 1
logs=$repo/build/check
mkdir -p "$logs"
bad=0

step() { # core, name, command...: runs it and shows its last line, or more if it fails
  local core=$1 log=$logs/$1-$2.log what="$1 $2"; shift 2
  if "$@" > "$log" 2>&1; then
    echo "PASS  $what: $(grep -E 'programs from|ALL PASS' "$log" | head -1)"
  else echo "FAIL  $what: $log"; grep -vE '^PASS' "$log" | tail -20; return 1; fi
}
# The unit tests at the same time: most of it is compiling.
pids=()
for core in "${cores[@]}"; do
  step "$core" unit "$ip/rv_core_$core/dv/run.sh" & pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid" || bad=1; done
# These use half of the processors each. They need only the unit test's model, not that it passes.
for core in "${cores[@]}"; do
  step "$core" tests "$ip/core_dv/sail/run.py" "$core" --tests --build "$repo/build/tests-$core" ||
    bad=1
  step "$core" random "$ip/core_dv/sail/run.py" "$core" "${random[@]}" || bad=1
  [ $testrig = 0 ] || step "$core" testrig "$ip/core_dv/sail/run.py" "$core" --testrig \
    "${random[@]}" --build "$repo/build/testrig-$core" || bad=1
done
[ $testrig = 1 ] || echo "LEFT OUT: the programs from TestRIG's generator, as there is no cabal"
[ $bad = 0 ] && echo "ALL PASS" || { echo "SOMETHING FAILED"; exit 1; }
