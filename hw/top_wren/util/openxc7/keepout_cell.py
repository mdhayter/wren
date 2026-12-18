#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Add one dummy LUT to a Yosys JSON netlist, for a nextpnr-xilinx keep-out area (openXC7).

nextpnr-xilinx has no keep-out constraint, but its partial-reconfiguration window
(-o pr-window=x0,y0,x1,y1 -o pr-cells=<prefix>) places only the cells named by the prefix inside the
window and keeps every other net's routing out of it. It needs at least one such cell: this adds a
LUT1 named <name> (input tied high, output unused), so a window with -o pr-cells=<name> keeps the
area empty.

usage: keepout_cell.py in.json out.json NAME
"""

import json
import sys


def main():
    src, dst, name = sys.argv[1:4]
    with open(src) as f:
        d = json.load(f)
    top = [m for m in d["modules"].values() if m.get("attributes", {}).get("top")]
    if len(top) != 1:
        sys.exit("expected one top module")
    top = top[0]
    if name in top["cells"]:
        sys.exit(f"cell {name} already exists")
    bit = 1 + max(b for m in d["modules"].values() for c in m.get("cells", {}).values()
                  for bits in c["connections"].values() for b in bits if isinstance(b, int))
    top["cells"][name] = {
        "hide_name": 0, "type": "LUT1", "parameters": {"INIT": "01"}, "attributes": {},
        "port_directions": {"I0": "input", "O": "output"},
        "connections": {"I0": ["1"], "O": [bit]},
    }
    top.setdefault("netnames", {})[name + "_o"] = {"hide_name": 0, "bits": [bit], "attributes": {}}
    with open(dst, "w") as f:
        json.dump(d, f)
    print(f"added {name} (LUT1)")


if __name__ == "__main__":
    main()
