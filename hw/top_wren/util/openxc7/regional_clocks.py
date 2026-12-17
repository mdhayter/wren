#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Pin small clock domains to chosen clock regions with BUFHCEs (openXC7, Yosys JSON netlist).

nextpnr-xilinx's placer does not keep each clock region within its 12 global clocks: on Wren it
packed the left column (X0Y1-X0Y4 had 13-17) and left the right column nearly empty, and its global
clock router then failed. For each named net (the output of a global buffer), this inserts a BUFHCE
between the net and its clock-pin loads, with a LOC on a site in the chosen region. Other loads (LUT
inputs, flop D) cannot be reached from a BUFHCE over the clock network; when a BUFG drives the net
they move to the BUFG's input (the same signal), so the BUFG drives only the BUFHCE. nextpnr's
global clock router routes such a net first, before the other clocks take the HROW track
(pack_clocking.cc route_clocks); with other loads it came late and found the track taken. nextpnr from
openXC7/nextpnr e60e8b84 (2026-11-29) on keeps the loads of a placed BUFHCE in its clock region
(the 2026-12-13 release's 7077312a does this for BUFR and BUFIO only). It must be a LOC: the packer
binds a BUFHCE's LOC before working out the region, but its BEL attribute only at placement, too
late. See README.md.

Usage: regional_clocks.py <in.json> <out.json> <net>=<site> ...
  e.g. 'top_wren.u_spi_device.clk_spi_in_buf=BUFHCE_X1Y0'
  Sites are device-wide names: BUFHCE_X0Y<12r..12r+11> drive clock region X0Y<r>, X1Y... X1Y<r>.
  A net name may end in [i] for one bit of a bus. 'bufg-from:<net>' names the output of the one
  BUFG whose input is driven by a cell reading <net>: for a clock made in logic, whose synthesised
  name changes from run to run (e.g. 'bufg-from:u_padring.gen_dio_pads[11].u_dio_pad.gen_input_only.in',
  spi_device's CSB clock).
"""
import json
import re
import sys

# Clock pins of 7-series cells: FD* C, RAMB*/DSP/SRL/IO CLK..., distributed RAM WCLK.
CLOCK_PIN = re.compile(r"C|WCLK|.*CLK.*")


def main():
    src, dst = sys.argv[1], sys.argv[2]
    pairs = [a.split("=", 1) for a in sys.argv[3:]]
    with open(src) as f:
        design = json.load(f)
    mod = next(m for m in design["modules"].values() if m.get("attributes", {}).get("top"))
    next_bit = 1 + max(b for net in mod["netnames"].values() for b in net["bits"]
                       if isinstance(b, int))

    def bit_of(name):
        if name.startswith("bufg-from:"):
            # A clock synthesis builds in logic has no stable name: find it as the output of the
            # BUFG (Yosys clkbufmap's) whose input comes from a cell that reads the named net.
            src_bit = bit_of(name[len("bufg-from:"):])
            readers = {c["connections"]["O"][0] for c in mod["cells"].values()
                       if "O" in c["connections"] and src_bit in sum(
                           (v for p, v in c["connections"].items() if p != "O"), [])}
            outs = [c["connections"]["O"][0] for c in mod["cells"].values()
                    if c["type"] == "BUFG" and c["connections"]["I"][0] in readers]
            if len(outs) != 1:
                sys.exit(f"{name}: {len(outs)} BUFGs fed from cells reading the net, need one")
            return outs[0]
        if name in mod["netnames"]:
            bits = mod["netnames"][name]["bits"]
            if len(bits) != 1:
                sys.exit(f"{name}: {len(bits)} bits, give one as {name}[i]")
            return bits[0]
        m = re.fullmatch(r"(.*)\[(\d+)\]", name)
        if m and m.group(1) in mod["netnames"]:
            return mod["netnames"][m.group(1)]["bits"][int(m.group(2))]
        sys.exit(f"{name}: no such net")

    for n, (name, site) in enumerate(pairs):
        old = bit_of(name)
        new = next_bit
        next_bit += 1
        driver = next((c for c in mod["cells"].values()
                       if c["type"] == "BUFG" and c["connections"].get("O") == [old]), None)
        data_bit = driver["connections"]["I"][0] if driver else old
        moved = left = 0
        for cell in mod["cells"].values():
            for pname, direction in cell.get("port_directions", {}).items():
                if direction == "input":
                    bits = cell["connections"][pname]
                    if old not in bits:
                        continue
                    if CLOCK_PIN.fullmatch(pname):
                        cell["connections"][pname] = [new if b == old else b for b in bits]
                        moved += sum(1 for b in bits if b == old)
                    elif cell is not driver:
                        cell["connections"][pname] = [data_bit if b == old else b for b in bits]
                        left += sum(1 for b in bits if b == old)
        mod["cells"][f"openxc7_regional_bufh{n}"] = {
            "hide_name": 0,
            "type": "BUFHCE",
            "parameters": {"CE_TYPE": "SYNC", "INIT_OUT": "00000000000000000000000000000000",
                           "IS_CE_INVERTED": "0"},
            "attributes": {"LOC": site},
            "port_directions": {"I": "input", "CE": "input", "O": "output"},
            "connections": {"I": [old], "CE": ["1"], "O": [new]},
        }
        mod["netnames"][f"openxc7_regional_bufh{n}_o"] = {"hide_name": 0, "bits": [new],
                                                           "attributes": {}}
        where = "moved to the BUFG input" if driver else "left on the net (no BUFG driver)"
        print(f"{name}: {moved} clock load(s) behind BUFHCE at {site}, {left} other load(s) {where}",
              flush=True)
    with open(dst, "w") as f:
        json.dump(design, f)


if __name__ == "__main__":
    main()
