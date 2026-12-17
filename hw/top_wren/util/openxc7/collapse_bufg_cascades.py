#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Remove BUFGs fed by another global buffer in a Yosys JSON netlist (openXC7).

A BUFG whose input is the output of a BUFG, BUFGCE or BUFGMUX carries the same clock as its source;
its loads are moved to the source net and the BUFG is deleted. Wren has ten such cascades (clkmgr's
powerup and aon buffers, AST's bypassed divider buffer, the OHCI 48 MHz buffer). Each is one more
global clock net, and nextpnr-xilinx (which does not keep each clock region within its 12 global
clocks) failed to route thousands of clock loads on the dedicated network with 30 of them.
See README.md.

Usage: collapse_bufg_cascades.py <in.json> <out.json>
"""
import json
import sys

GLOBAL_BUFS = {"BUFG", "BUFGCE", "BUFGMUX", "BUFGCTRL"}


def main():
    src, dst = sys.argv[1], sys.argv[2]
    with open(src) as f:
        design = json.load(f)
    for mname, mod in design["modules"].items():
        cells = mod.get("cells", {})
        driver = {}
        for cname, cell in cells.items():
            for pname, direction in cell.get("port_directions", {}).items():
                if direction == "output":
                    for b in cell["connections"].get(pname, []):
                        driver[b] = cname
        port_bits = set()
        for port in mod.get("ports", {}).values():
            port_bits.update(b for b in port["bits"] if isinstance(b, int))

        # Map each removed BUFG's output bit to its input bit, following chains to the root.
        remap = {}
        for cname, cell in cells.items():
            if cell["type"] != "BUFG":
                continue
            i, o = cell["connections"]["I"][0], cell["connections"]["O"][0]
            src_cell = driver.get(i)
            if src_cell is None or cells[src_cell]["type"] not in GLOBAL_BUFS or o in port_bits:
                continue
            remap[o] = i
        removed = []
        for cname in [c for c in cells if cells[c]["type"] == "BUFG"
                      and cells[c]["connections"]["O"][0] in remap]:
            removed.append(cname)
            del cells[cname]

        def root(b):
            while b in remap:
                b = remap[b]
            return b

        for cell in cells.values():
            for pname, bits in cell["connections"].items():
                cell["connections"][pname] = [root(b) if isinstance(b, int) else b for b in bits]
        for net in mod.get("netnames", {}).values():
            net["bits"] = [root(b) if isinstance(b, int) else b for b in net["bits"]]
        for cname in sorted(removed):
            print(f"{mname}: removed {cname}")
        if removed:
            print(f"{mname}: {len(removed)} cascaded BUFG(s) removed")
    with open(dst, "w") as f:
        json.dump(design, f)


if __name__ == "__main__":
    main()
