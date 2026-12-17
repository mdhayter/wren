#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Disconnect unloaded outputs of wrapped Xilinx primitives in a Yosys JSON netlist (openXC7).

gen_prim_stubs.py's wrappers (for primitives with real parameters: MMCME2_ADV, STARTUPE2) connect
every output port, so outputs the RTL leaves open (such as MMCME2_ADV CLKOUT3B) reach nextpnr as
driven nets with no loads. nextpnr-xilinx's router1 then fails ("No wire found for port CLKOUT3B")
because the chipdb has no wire for some of them. Vivado sees these ports unconnected; this makes the
netlist match. See README.md.

Usage: drop_unused_outputs.py <in.json> <out.json> <cell type>...
"""
import json
import sys


def main():
    src, dst, types = sys.argv[1], sys.argv[2], set(sys.argv[3:])
    with open(src) as f:
        design = json.load(f)
    for mname, mod in design["modules"].items():
        used = set()
        for port in mod.get("ports", {}).values():
            if port["direction"] != "input":
                used.update(b for b in port["bits"] if isinstance(b, int))
        for cell in mod.get("cells", {}).values():
            for pname, direction in cell.get("port_directions", {}).items():
                if direction != "output":
                    used.update(b for b in cell["connections"].get(pname, []) if isinstance(b, int))
        for cname, cell in mod.get("cells", {}).items():
            if cell["type"] not in types:
                continue
            for pname, direction in list(cell.get("port_directions", {}).items()):
                bits = cell["connections"].get(pname, [])
                if direction == "output" and not any(isinstance(b, int) and b in used for b in bits):
                    del cell["connections"][pname]
                    del cell["port_directions"][pname]
                    print(f"{mname}: {cname}.{pname} disconnected")
    with open(dst, "w") as f:
        json.dump(design, f)


if __name__ == "__main__":
    main()
