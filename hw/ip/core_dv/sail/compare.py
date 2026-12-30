#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Compare a core's instruction trace with that of Sail, the official model of RISC-V.

Both ran the same program. Every instruction must have the same address and instruction word, trap
in both or in neither, write the same value to the same register, and access memory at the same
address, a store also with the same size and data. Stops at the first difference and shows what led
to it. CSR writes and the cause of a trap show only when the program reads them.

A pass needs the store that ends the program (--exit) in both traces, so a trace that is cut off or
empty fails.
"""
import argparse
import re
import sys
from collections import Counter, deque
from typing import Dict, Iterable, Iterator, NamedTuple, Optional, Tuple

from cores import CORES


class Step(NamedTuple):
    """One instruction, or a fetch that failed (insn is None)."""
    pc: int
    insn: Optional[int]
    trap: bool
    rd: Optional[Tuple[int, int]]  # register and value; None also for x0
    load: Optional[int]  # address
    store: Optional[Tuple[int, int, int]]  # address, bytes, data

    def __str__(self) -> str:
        text = f"{self.pc:08x} "
        text += "fetch fails" if self.insn is None else f"{self.insn:08x}"
        if self.trap:
            text += " trap"
        if self.rd:
            text += f" x{self.rd[0]}={self.rd[1]:08x}"
        if self.load is not None:
            text += f" load {self.load:08x}"
        if self.store:
            addr, size, data = self.store
            text += f" store {addr:08x}={data:0{2 * size}x}"
        return text


class TraceError(Exception):
    """A line that the comparison doesn't know how to treat."""


def read_kudu(lines: Iterable[str]) -> Iterator[Step]:
    """Read trace_kudu_core.log, which Kudu's tracer writes as instructions commit."""
    for n, line in enumerate(lines, 1):
        if n == 1:
            continue  # the headings
        fields = line.rstrip("\n").split("\t", 4)
        if not line.endswith("\n"):
            raise TraceError(f"line {n}: cut off")
        if "==>" in line:
            raise TraceError(
                f"line {n}: an interrupt, which Sail can't follow")
        if len(fields) < 5:
            raise TraceError(f"line {n}: too short")
        pc, insn, text = int(fields[2], 16), int(fields[3], 16), fields[4]
        if "-->" in text:
            yield Step(pc, insn, True, None, None, None)
            continue
        rd = load = store = None
        # After a value there may be "+0x...", its capability half: 0 here.
        found = re.search(r"\bx(\d+)=0x([0-9a-f]{8})", text)
        if found and int(found[1]):
            rd = int(found[1]), int(found[2], 16)
        found = re.search(
            r"\bPA:0x([0-9a-f]{8}) (load|store):0x(\?*)([0-9a-f]+)", text)
        if found:
            addr = int(found[1], 16)
            if found[2] == "load":
                load = addr
            else:
                store = addr, len(found[4]) // 2, int(found[4], 16)
        yield Step(pc, insn, False, rd, load, store)


def read_wren(lines: Iterable[str]) -> Iterator[Step]:
    """Read the traces of our own tracers, described in rv_core_vexii/dv/vexii_tracer.sv."""
    for n, line in enumerate(lines, 1):
        if not line.endswith("\n"):
            raise TraceError(f"line {n}: cut off")
        kind, *fields = line.split()
        if kind == "N":
            raise TraceError(
                f"line {n}: an interrupt, which Sail can't follow")
        if kind not in ("I", "T") or len(fields) < 2:
            raise TraceError(f"line {n}: {line.strip()}")
        step = Step(int(fields[0], 16), int(fields[1], 16), kind == "T", None,
                    None, None)
        rest = iter(fields[2:] if kind == "I" else [])
        for field in rest:
            if field == "load":
                step = step._replace(load=int(next(rest), 16))
            elif field == "store":
                addr, size, data = next(rest), next(rest), next(rest)
                step = step._replace(store=(int(addr, 16), int(size),
                                            int(data, 16)))
            else:
                number, data = field[1:].split("=")
                step = step._replace(rd=(int(number), int(data, 16)))
        yield step


def read_sail(lines: Iterable[str]) -> Iterator[Step]:
    """Read Sail's text trace (--trace-instr --trace-gpr --trace-mem --trace-exception)."""
    step = None
    for n, line in enumerate(lines, 1):
        found = re.match(r"\[\d+\] \[\w+\]: 0x(\w+) \(0x(\w+)\)", line)
        if found:
            if step:
                yield step
            step = Step(int(found[1], 16), int(found[2], 16), False, None,
                        None, None)
            continue
        found = re.match(r"handling (exc|int)#(\S+) .*\| tval=0x(\w+)", line)
        if found:
            if found[1] == "int":
                raise TraceError(f"line {n}: an interrupt")
            if found[2].startswith("fetch-"):
                if step:
                    yield step
                step = Step(int(found[3], 16), None, True, None, None, None)
            elif step:
                step = Step(step.pc, step.insn, True, None, None, None)
            continue
        if not step:
            continue
        found = re.match(r"x(\d+) <- 0x(\w+)", line)
        if found:
            step = step._replace(rd=(int(found[1]), int(found[2], 16)))
            continue
        found = re.match(r"mem\[([RW]),0x(\w+)\] (?:<-|->) 0x(\w+)", line)
        if found:
            # A misaligned access can come in parts, the lowest address first.
            addr, size = int(found[2], 16), len(found[3]) // 2
            data = int(found[3], 16)
            if found[1] == "R":
                if step.load is None:
                    step = step._replace(load=addr)
            elif step.store is None:
                step = step._replace(store=(addr, size, data))
            else:
                first, done, low = step.store
                if addr != first + done:
                    raise TraceError(f"line {n}: parts of a store in disorder")
                step = step._replace(store=(first, done + size,
                                            low | data << 8 * done))
    if step:
        yield step


def difference(core: Step, sail: Step) -> str:
    """What differs between the two steps, or an empty string."""
    if sail.insn is None:
        # Sail gives the address that failed: the instruction's, or its second half's.
        if not core.trap:
            return "only Sail's fetch fails"
        return "" if sail.pc in (core.pc, core.pc + 2) else "address"
    if core.pc != sail.pc:
        return "address"
    if core.trap != sail.trap:
        return "only the core traps" if core.trap else "only Sail traps"
    if core.insn != sail.insn:
        return "instruction"
    if core.trap:
        return ""
    if core.rd != sail.rd:
        return "register write"
    if core.load != sail.load:
        return "load address"
    if core.store != sail.store:
        return "store"
    return ""


class Mismatch(Exception):
    """The first difference: what differs, and the instructions around it."""

    def __init__(self, what: str, detail: str) -> None:
        super().__init__(detail)
        self.what = what


def compare(core: Iterator[Step], sail: Iterator[Step], exit_addr: int,
            context: int) -> Counter:
    """Compare up to the store to exit_addr. Returns how much of each kind there was."""
    count: Counter = Counter()
    last: deque = deque(maxlen=context)
    registers: Dict[int, int] = {}
    for core_step in core:
        sail_step = next(sail, None)
        n = count["instructions"]
        if sail_step is None:
            raise Mismatch("Sail's trace ends",
                           f"Sail's trace ends after {n} instructions")
        count["instructions"] += 1
        # Exit code 0x100 resets the core, which may be too early for its trace. The part up to
        # there is compared.
        if sail_step.store == (exit_addr, 4, 0x100):
            return count
        # Allowed: only one of them shows a write that changes nothing. Kudu
        # doesn't do the write of a compressed hint, such as c.addi with 0.
        if core_step.rd is None and sail_step.rd is not None:
            number, data = sail_step.rd
            if registers.get(number) == data:
                sail_step = sail_step._replace(rd=None)
                count["allowed: write without effect"] += 1
        what = difference(core_step, sail_step)
        if core_step.rd is not None:
            registers[core_step.rd[0]] = core_step.rd[1]
        if what:
            before = "\n".join(f"        {step}" for step in last)
            raise Mismatch(
                what, f"instruction {n + 1}: {what}\n{before}\n"
                f"  core: {core_step}\n  Sail: {sail_step}")
        last.append(core_step)
        count["register writes"] += core_step.rd is not None
        count["loads"] += core_step.load is not None
        count["stores"] += core_step.store is not None
        count["traps"] += core_step.trap
        if core_step.store and core_step.store[0] == exit_addr:
            return count
    raise Mismatch(
        "the core's trace ends",
        f"the core's trace ends after {count['instructions']} instructions, "
        "before the program's end")


READERS = {"kudu": read_kudu, "vexii": read_wren}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("core", choices=sorted(READERS))
    parser.add_argument("core_trace", type=argparse.FileType("r"))
    parser.add_argument("sail_trace", type=argparse.FileType("r"))
    parser.add_argument("--exit",
                        type=lambda text: int(text, 16),
                        metavar="ADDRESS",
                        help="address of the store that ends the program, in "
                        "hex (default: the core's bench's)")
    parser.add_argument("--context",
                        type=int,
                        default=8,
                        help="instructions to show before a difference "
                        "(default 8)")
    args = parser.parse_args()
    try:
        count = compare(READERS[args.core](args.core_trace),
                        read_sail(args.sail_trace), args.exit or
                        CORES[args.core].exit_addr, args.context)
        print(", ".join(f"{n} {name}" for name, n in count.items()))
    except Mismatch as mismatch:
        sys.exit(str(mismatch))
    except TraceError as error:
        sys.exit(f"trace: {error}")


if __name__ == "__main__":
    main()
