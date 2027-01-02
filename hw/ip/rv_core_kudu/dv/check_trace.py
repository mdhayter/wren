#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Check Kudu's instruction trace of a test program.

Follows the program through the trace. Every instruction must
- be the one the previous leads to: next address, branch or jump target, trap entry, return from a
  trap or from debug mode;
- be the program's at that address, or a word that the program stored there earlier (which of
  several is not checked). Only a fetch that traps may be elsewhere;
- read the register values that the trace says were last written.

For programs without compressed instructions, which store code as whole words. Traps are in direct
mode.
"""
import argparse
import re
import struct
import sys
from collections import defaultdict

HALT = 0x80030800  # DmHaltAddr in rv_core_kudu_tb
DEBUG_EXC = 0x80030808  # DmExceptionAddr there
MTVEC, MEPC = 0x305, 0x341


def sext(v, bits):
    return (v ^ (1 << (bits - 1))) - (1 << (bits - 1))


def hex_address(text):
    return int(text, 16)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("program",
                        type=argparse.FileType("rb"),
                        help="the program, as a binary")
    parser.add_argument("trace",
                        type=argparse.FileType("r"),
                        help="trace_kudu_core.log")
    parser.add_argument("base",
                        type=hex_address,
                        nargs="?",
                        default=0x80000000,
                        metavar="BASE",
                        help="load address, in hex (default 80000000)")
    parser.add_argument("--start",
                        type=hex_address,
                        default=0x80000080,
                        help="first address, in hex (default 80000080)")
    parser.add_argument("--min",
                        type=int,
                        default=1000,
                        help="fail with fewer instructions (default 1000)")
    args = parser.parse_args()
    base, start = args.base, args.start

    image = args.program.read()
    code = struct.unpack(f"<{len(image) // 4}I", image[:len(image) // 4 * 4])
    stored = defaultdict(set)  # words the program wrote, by address
    regs = {0: 0}
    want = {start}  # addresses that may come next
    mtvec, mepc, dpc = {base}, None, None
    count = {
        "instructions": 0,
        "in stored code": 0,
        "traps": 0,
        "interrupts": 0,
        "debug": 0,
        "resets": 0
    }
    cycle = 0
    in_debug = False

    def fail(msg):
        sys.exit(f"line {n}: {msg}: {line.strip()}")

    for n, line in enumerate(args.trace, 1):
        if n == 1 or line[:2] in ("N ", "D "):  # the headings, and the bench's
            continue
        f = line.split("\t")
        if int(f[1]) < cycle:  # the cycle counter only starts over at a reset
            count["resets"] += 1
            regs, want, mtvec, mepc, dpc = {0: 0}, {start}, {base}, None, None
            in_debug = False
        cycle = int(f[1])
        if "==>" in line:
            count["interrupts"] += 1
            mepc = want
            want = mtvec
            continue
        pc, insn, text = int(f[2], 16), int(f[3], 16), line.split("\t", 4)[4]
        if pc not in want:
            if pc != HALT:
                fail(f"expected {', '.join(f'{a:08x}' for a in sorted(want))}")
            count["debug"] += 1
            dpc = want
            in_debug = True
        trap = "-->" in text
        i = (pc - base) // 4
        inside = 0 <= i < len(code)
        if not (inside and code[i] == insn):
            if insn in stored[pc]:
                count["in stored code"] += not trap
            elif inside:
                fail(f"the program has {code[i]:08x} here")
            elif not trap:
                fail("not the program's code")
        # (A value may be followed by "+0x...", its capability half: 0 here.)
        for r, v in re.findall(r"\bx(\d+):0x([0-9a-f]+)", text):
            if regs.get(int(r), int(v, 16)) != int(v, 16):
                fail(f"x{r} was {regs[int(r)]:08x}")
        op, rs1 = insn & 0x7f, insn >> 15 & 31
        nxt = {(pc + 4) & 0xffffffff}
        if trap:
            count["traps"] += 1
            if in_debug:
                want = {DEBUG_EXC}
                continue
            mepc = {pc}
            want = mtvec
            continue
        count["instructions"] += 1
        if op == 0x63:
            off = (insn >> 8 & 0xf) << 1 | (insn >> 25 &
                                            0x3f) << 5 | (insn >> 7 & 1) << 11
            nxt.add((pc + sext(off | (insn >> 31) << 12, 13)) & 0xffffffff)
        elif op == 0x6f:
            off = (insn >> 21 & 0x3ff) << 1 | (insn >> 20 & 1) << 11 | (
                insn >> 12 & 0xff) << 12
            nxt = {(pc + sext(off | (insn >> 31) << 20, 21)) & 0xffffffff}
        elif op == 0x67:
            nxt = {(regs[rs1] + sext(insn >> 20, 12)) & 0xfffffffe}
        elif insn == 0x30200073:
            nxt = mepc
        elif insn == 0x7b200073:
            nxt = dpc
            in_debug = False
        elif op == 0x73 and insn >> 20 == MEPC and insn >> 12 & 7 == 1:
            mepc = {regs[rs1]}
        elif op == 0x73 and insn >> 20 == MTVEC and insn >> 12 & 7 == 1:
            mtvec = {regs[rs1]}
        want = nxt
        for r, v in re.findall(r"\bx(\d+)=0x([0-9a-f]{8})", text):
            if int(r):
                regs[int(r)] = int(v, 16)
        # Whole words only: other stores show the bytes they leave alone as "??".
        for a, v in re.findall(r"\bPA:0x([0-9a-f]{8}) store:0x([0-9a-f]{8})\b",
                               text):
            stored[int(a, 16)].add(int(v, 16))
    if count["instructions"] < args.min:
        sys.exit(f"only {count['instructions']} instructions")
    print(", ".join(f"{v} {k}" for k, v in count.items() if v))


if __name__ == "__main__":
    main()
