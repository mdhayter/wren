#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Size and speed of Kudu plus cache, core only, on the Genesys 2 and Nexys Video parts (about 8 minutes).
#   hw/ip/kudu_icache/fpga/run.sh [build-dir]
# Needs vivado on the PATH, and the Pavona checkout next to this repository with its Python venv.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
pavona=$(cd "$repo/../pavona" && pwd)
build=${1:-$repo/build/kudu-icache-fpga}
command -v vivado > /dev/null || { echo "No vivado on the PATH"; exit 1; }
rm -rf "$build"; mkdir -p "$build"; build=$(cd "$build" && pwd)
(source "$pavona/.venv/bin/activate" && cd "$pavona" &&
  fusesoc --cores-root hw --cores-root "$repo/hw/vendor" --cores-root "$here/.." \
    run --build-root "$build/setup" --setup --target=fpga lowrisc:dv:kudu_icache_tb) > "$build/setup.log" 2>&1
list=$(ls "$build"/setup/*/fpga-verilator/*.vc)
go() { # name, part, clock period in ns
  mkdir "$build/$1"; cd "$build/$1"
  vivado -mode batch -nojournal -log v.log -source "$here/ooc.tcl" -tclargs "$list" "$2" "$3" > /dev/null 2>&1 ||
    { echo "$1: vivado failed"; grep -E "^ERROR" v.log | head -5; return 1; }
  grep -E "^DONE" v.log | head -3
  grep -E "Slice LUTs|Block RAM Tile  " util.rpt | cut -c1-90
  grep -E "u_icache |u_kudu " hier.rpt | cut -c1-110
  grep -E "Source:|Destination:" timing.rpt | head -4
}
go genesys2 xc7k325tffg900-2 10 > "$build/genesys2.txt" & a=$!
go nexysvideo xc7a200tsbg484-1 17 > "$build/nexysvideo.txt" & b=$!
bad=0; wait $a || bad=1; wait $b || bad=1
cat "$build/genesys2.txt" "$build/nexysvideo.txt"
exit $bad
