#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Make the labels in a Wren top's Bazel files work from this repository.

Pavona's generators write every label as "//...", as for a top inside Pavona. Here "//" is this
repository (pavona_wren), so:
- in BUILD files, a label outside this repository becomes "@pavona_pavona//...";
- in .bzl files, a load() from outside this repository becomes "@pavona_pavona//...", and a string
  label becomes "@pavona_pavona//..." or, for one of this repository's, str(Label("//...")), since
  Pavona's rules resolve these strings in their own repository.
This repository's labels are:
- those in a top here (hw/top_*) and in its other packages under hw (hw/wren, hw/ip/usb_ohci);
- those of targets it defines elsewhere, at the paths Pavona would give them (as
  sw/device/lib/dif:usb_ohci beside Pavona's sw/device/lib/dif:pinmux): the package's BUILD file
  here defines the target's name.
The generators look for the blocks in hw/ip here inside the top (a link to the block's data is
enough for them), so "//hw/top_<name>/ip/<ip>:..." becomes "//hw/ip/<ip>:..." for those.
"//visibility:..." and select()'s "//conditions:default" stay as they are. Idempotent; symlinks
(files shared with the Pavona checkout) are left alone.
"""
import argparse
import re
from pathlib import Path

PAVONA = "@pavona_pavona//"
REPO = Path(__file__).resolve().parents[1]

# A label string "//pkg..." not already qualified with a repository.
LABEL = re.compile(r'(?<![@\w])"//([^"]*)"')
LOAD = re.compile(r'(\bload\(\s*)"//([^"]*)"')
STR_LABEL = re.compile(r'(?<!Label\()"//([^"]*)"')


def defined_here(path: str) -> bool:
    """Whether this repository's BUILD file for the label's package defines its target."""
    pkg, _, name = path.partition(":")
    name = name or pkg.rsplit("/", 1)[-1]
    for build in ("BUILD", "BUILD.bazel"):
        f = REPO / pkg / build
        if f.is_file() and re.search(rf'\bname\s*=\s*"{re.escape(name)}"',
                                     f.read_text()):
            return True
    return False


def own(path: str) -> bool:
    pkg = path.partition(":")[0]
    top = re.match(r"hw/top_\w+", pkg)
    if top and (REPO / top.group(0)).is_dir():
        return True
    if pkg.startswith("hw/") and (REPO / pkg / "BUILD").is_file():
        return True
    return defined_here(path)


def shared_ip(text: str) -> str:
    """Point labels of a block in hw/ip here, written as the top's own, at the block."""

    def sub(m):
        return f"//hw/ip/{m.group(1)}" if (REPO / "hw/ip" /
                                           m.group(1)).is_dir() else m.group(0)

    return re.sub(r"//hw/top_\w+/ip/(\w+)(?=:)", sub, text)


def fix_build(text: str) -> str:
    text = shared_ip(text)

    def sub(m):
        path = m.group(1)
        if own(path) or path.startswith(
                "visibility:") or path == "conditions:default":
            return m.group(0)
        return f'"{PAVONA}{path}"'

    return LABEL.sub(sub, text)


def fix_bzl(text: str) -> str:
    text = shared_ip(text)

    def load(m):
        path = m.group(2)
        return m.group(0) if own(path) else f'{m.group(1)}"{PAVONA}{path}"'

    text = LOAD.sub(load, text)
    out = []
    for line in text.splitlines(keepends=True):
        if re.match(r'\s*load\(', line) or line.lstrip().startswith("#"):
            out.append(line)
            continue

        def sub(m):
            path = m.group(1)
            if own(path):
                return f'str(Label("//{path}"))'
            if path.startswith("visibility:") or path == "conditions:default":
                return m.group(0)
            return f'"{PAVONA}{path}"'

        out.append(STR_LABEL.sub(sub, line))
    return "".join(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("root", type=Path, help="the directory of the top")
    root = parser.parse_args().root
    if not root.is_dir():
        parser.error(f"{root} is not a directory")
    changed = 0
    for p in sorted(root.rglob("*")):
        if p.is_symlink() or not p.is_file():
            continue
        if p.name in ("BUILD", "BUILD.bazel"):
            fix = fix_build
        elif p.suffix == ".bzl":
            fix = fix_bzl
        else:
            continue
        old = p.read_text()
        new = fix(old)
        if new != old:
            p.write_text(new)
            changed += 1
    print(f"fix-labels: {changed} files changed under {root}")


if __name__ == "__main__":
    main()
