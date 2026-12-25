#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Regenerate a Wren top out of tree, with the generators of the Pavona checkout next door.
# First the top's own files, from the templates in hw/wren/top. Then the same steps as
# `make -C hw top_and_cmdgen TOPS=top_<name>` (hw/Makefile, `%_gen`), with the top directory here
# instead of under the checkout's hw/. Run in the checkout's venv:
#   source ../pavona/.venv/bin/activate && util/regen.sh [top...]
# Without arguments, all of them (TOPS in util/wren_boards.py).
set -euo pipefail
WREN=$(cd "$(dirname "$0")/.." && pwd)
PRJ=$(cd "$WREN/../pavona" && pwd)
SEED_MODE=${SEED_MODE:-testing}
export PYTHONPATH=$WREN/util  # wren_boards, for the templates
if [ $# = 0 ]; then
  # In a variable first, so that a failure stops the script (set -e).
  tops=$(python3 -c 'import wren_boards; print(*wren_boards.TOPS)')
  # shellcheck disable=SC2086  # one word for each top
  set -- $tops
fi

# The Pavona commit that the tops were last checked against.
tested=$(cat "$WREN/PAVONA_COMMIT")
if [ "$(git -C "$PRJ" rev-parse HEAD)" != "$tested" ]; then
  echo "Warning: ../pavona is not at ${tested:0:10}, which Wren was tested with (PAVONA_COMMIT)" >&2
fi

cd "$PRJ"
# IPs with their own RTL here, in hw/ip: their register files, from their descriptions (as
# hw/Makefile's regs target does for Pavona's hw/ip).
for ip in rv_core_kudu rv_core_vexii usb_ohci; do
  util/regtool.py -r -t "$WREN/hw/ip/$ip/rtl" "$WREN/hw/ip/$ip/data/$ip.hjson"
done

for name in "$@"; do
  TOP=top_$name
  D=$WREN/hw/$TOP
  cfg=$D/data/autogen/$TOP.gen.hjson
  seed=$D/data/autogen/$TOP.secrets.$SEED_MODE.gen.hjson
  python3 "$WREN/util/render-top.py" "$name"
  util/topgen.py -t "$D/data/$TOP.hjson" -s "$D/data/${TOP}_seed.$SEED_MODE.hjson" -o "$D/"
  # In a variable first, so that a failure of the lister stops the script (set -e).
  ipgens=$(util/top_cm_and_blocks.py -t "$cfg" --filter ipgen get_blocks)
  for ipgen in $ipgens; do
    util/gen_top_ipconfigs.py --seedcfg "$seed" --ips "$ipgen" --outdir "$D/ip_autogen/$ipgen/data" -t "$cfg"
    util/ipgen.py generate -C "hw/ip_templates/$ipgen" --force --outdir "$D/ip_autogen/$ipgen" \
      --config-file "$D/ip_autogen/$ipgen/data/${TOP}_$ipgen.ipconfig.hjson"
  done
  for xbar in xbar_main xbar_peri xbar_mbx xbar_dbg; do
    util/gen_top_ipconfigs.py --ips "$xbar" --xbars -s "$seed" --outdir "$D/ip/$xbar/data/autogen" -t "$cfg"
    out=$D/ip/$xbar/data/autogen/$xbar.gen.hjson
    if [ -f "$out" ]; then util/tlgen.py --libname "$TOP" -t "$out" -o "$D/ip/$xbar"; else rm -rf "$D/ip/$xbar"; fi
  done
  util/gen_top_sv.py -t "$cfg" -s "$seed" -p "$WREN/hw/wren/templates"
  util/gen_top_docs.py -t "$cfg"
  util/gen_top_sw.py -t "$cfg"
  util/gen_top_host.py -t "$cfg" --top-dir "$D" --jtag-id-pkg "$WREN/hw/wren/rtl/jtag_id_pkg.sv"

  # Labels for this repository (see util/fix-labels.py).
  python3 "$WREN/util/fix-labels.py" "$D"
done
