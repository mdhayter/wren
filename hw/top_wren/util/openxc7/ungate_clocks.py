#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Bypass named clock-gate BUFGCEs in a Yosys JSON netlist (openXC7).

nextpnr times a clock behind a BUFGCE as its own domain and only reports the paths into and out of
it ("Max delay"), without checking them or weighting them in placement. Ibex's core clock gate
(prim_clock_gating, a BUFGCE) puts Ibex in its own domain, so the Ibex <-> crossbar paths, the
critical ones, go unchecked. This moves the loads of each named gate to its input net and deletes
the gate: the clock is never gated (as prim_clock_gating's NoFpgaGate), and nextpnr sees one domain.

usage: ungate_clocks.py in.json out.json CELL_SUFFIX...
"""

import json
import sys


def main():
    src, dst, suffixes = sys.argv[1], sys.argv[2], sys.argv[3:]
    with open(src) as f:
        design = json.load(f)
    done = 0
    for mname, mod in design["modules"].items():
        if not mod.get("attributes", {}).get("top"):
            continue
        cells = mod["cells"]
        for suffix in suffixes:
            hits = [c for c in cells if c.endswith(suffix) and cells[c]["type"] in ("BUFGCE", "BUFGCTRL")]
            if len(hits) != 1:
                sys.exit(f"{suffix}: {len(hits)} matching gate cells, want 1")
            name = hits[0]
            cell = cells.pop(name)
            conns = cell["connections"]
            i = conns["I0"][0] if "I0" in conns else conns["I"][0]
            o = conns["O"][0]
            for c in cells.values():
                for p, bits in c["connections"].items():
                    c["connections"][p] = [i if b == o else b for b in bits]
            for p in mod.get("ports", {}).values():
                p["bits"] = [i if b == o else b for b in p["bits"]]
            print(f"{mname}: bypassed {name} ({cell['type']})")
            done += 1
    if done != len(suffixes):
        sys.exit("top module not found")
    with open(dst, "w") as f:
        json.dump(design, f)


if __name__ == "__main__":
    main()
