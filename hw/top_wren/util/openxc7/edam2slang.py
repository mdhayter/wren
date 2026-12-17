#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Write a read_slang command file (-F format) from a FuseSoC EDAM file.

Usage: edam2slang.py <work_root with the .eda.yml> <out.f> [NAME=VALUE ...]
Source files keep the EDAM order; include files become +incdir directories; vlogdefine parameters
with a default become defines; NAME=VALUE pairs override or add top parameters (-G); give a
string value with its quotes (NAME="text").
"""
import glob
import os
import sys

import yaml


def main():
    root, out = sys.argv[1], sys.argv[2]
    overrides = dict(a.split("=", 1) for a in sys.argv[3:])
    edam = yaml.safe_load(open(glob.glob(os.path.join(root, "*.eda.yml"))[0]))
    lines = []
    incdirs = []
    for f in edam["files"]:
        path = os.path.join(root, f["name"])
        if f.get("file_type") not in ("systemVerilogSource", "verilogSource"):
            continue
        if f.get("is_include_file"):
            d = os.path.join(root, f.get("include_path") or os.path.dirname(f["name"]))
            if d not in incdirs:
                incdirs.append(d)
            continue
        lines.append(path)
    params = edam.get("parameters", {})
    for name, p in params.items():
        if p.get("paramtype") == "vlogdefine" and (p.get("default") or name == "SYNTHESIS"):
            v = p.get("default", True)
            lines.insert(0, f"-D{name}={1 if v is True else v}")
    for name, v in overrides.items():
        # slang's command-file parser strips bare quotes; escaped ones keep a string literal.
        lines.insert(0, f"-G{name}={v}".replace('"', '\\"'))
    for d in reversed(incdirs):
        lines.insert(0, f"-I{d}")
    with open(out, "w") as fh:
        fh.write("\n".join(lines) + "\n")
    print(f"{out}: {len(lines)} lines, top {edam['toplevel']}")


if __name__ == "__main__":
    main()
