#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# CoreMark in a top's Verilator model; see usage below. Bazel's own test of it
# (coremark_test_sim_verilator) works too, but also writes the instruction trace, about a gigabyte.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: util/coremark-sim.sh [-z] wren|cactuswren|giantwren [bazel options...]
  -z  with the options Pavona builds its software with (-Oz), instead of -O3
A run takes 2 to 4 minutes; its files go to build/coremark/<top>.
Kudu without its instruction cache: cactuswren --no//hw/top_cactuswren/sw:kudu_icache
EOF
}

# Pavona's -Oz comes after any --copt, and it limits inlining; so switch that off and give the
# compiler proper its option.
opt=(--features=-minsize "--per_file_copt=.*coremark.*@-Xclang,-O3")
while getopts "zh" arg; do
  case $arg in
    z) opt=() ;;
    h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[ $# -ge 1 ] || { usage >&2; exit 2; }
top=$1
shift
case $top in
  wren) config=() ;;
  cactuswren) config=(--config=kudu) ;;
  giantwren) config=(--config=vexii) ;;
  *) usage >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."
out=$PWD/build/coremark/$top
rm -rf "$out"
mkdir -p "$out"
test=third_party/coremark/top_egret/coremark_test_sim_verilator
../pavona/.bin/bazelisk build "${config[@]}" "${opt[@]}" "$@" "@pavona_pavona//${test%/*}:${test##*/}" \
  > "$out/build.log" 2>&1 || { grep -E "ERROR|error:" "$out/build.log"; exit 1; }
ext=bazel-bin/external/pavona_pavona+
cp -L "$ext/$test.64.vmem" "$out/flash.vmem"
cp -L "$ext/sw/device/lib/testing/test_rom/test_rom_sim_verilator.32.vmem" "$out/rom.vmem"
# The model that the test uses is built for the host's tools.
# shellcheck disable=SC2012  # the newest
sim=$(ls -t "$PWD"/bazel-out/k8-opt-exec*/bin/external/pavona_pavona+/hw/build.verilator_real/"lowrisc_dv_top_${top}_"*/sim-verilator/Vchip_sim_tb |
  head -1)
cd "$out"
ln -s /dev/null trace_kudu_core.log      # Kudu's trace
ln -s /dev/null trace_core_00000000.log  # Ibex's
"$sim" --meminit=rom0,rom.vmem --meminit=flash0,flash.vmem --term-after-cycles=40000000 > log 2>&1 &
pid=$!
trap 'kill $pid 2> /dev/null || true' EXIT
while kill -0 $pid 2> /dev/null; do
  grep -qaE "Correct operation|Errors detected|FAIL" uart0.log 2> /dev/null && { sleep 1; break; }
  sleep 1
done
tr -d '\r' < uart0.log |
  grep -aE "Total ticks|Iterations  |CoreMark/MHz|Correct operation|Errors|ERROR|FAIL"
grep -qa "Correct operation" uart0.log
