#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Compare a core's instruction trace with that of Sail, the official model of RISC-V, or of Spike.

Both ran the same program. Every instruction must have the same address and instruction word, trap
in both or in neither, write the same value to the same register, and access memory at the same
address, a store also with the same size and data. Stops at the first difference and shows what led
to it. CSR writes and the cause of an exception show only when the program reads them.

With Spike the core can also take interrupts, in both the same one at the same place, and debug
requests.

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
    """One instruction, a fetch that failed (insn is None), or an interrupt or the start of debug
    mode (cause isn't None)."""
    pc: int  # for an interrupt the address to return to, or 0 if the trace doesn't say
    insn: Optional[int]
    trap: bool
    # More than one only for Zcmp
    writes: Tuple[Tuple[int, int], ...] = ()  # register (not x0) and value
    loads: Tuple[int, ...] = ()  # address
    stores: Tuple[Tuple[int, int, int], ...] = ()  # address, bytes, data
    partial: bool = False  # not yet the last part of a Zcmp instruction
    cause: Optional[int] = None
    pending: int = 0  # the interrupts that the core chose from, as in mip
    debug: bool = False  # debug mode starts, with dcsr's cause

    def is_zcmp(self) -> bool:
        return self.insn is not None and self.insn & 0xFFFFE003 == 0xA002

    def __str__(self) -> str:
        if self.debug:
            return f"debug mode, cause {self.cause}"
        if self.cause is not None:
            return f"interrupt {self.cause}, pending {self.pending:03x}"
        text = f"{self.pc:08x} "
        text += "fetch fails" if self.insn is None else f"{self.insn:08x}"
        if self.trap:
            text += " trap"
        text += "".join(f" x{rd}={data:08x}" for rd, data in self.writes)
        text += "".join(f" load {addr:08x}" for addr in self.loads)
        text += "".join(f" store {addr:08x}={data:0{2 * size}x}"
                        for addr, size, data in self.stores)
        return text


class TraceError(Exception):
    """A line that the comparison doesn't know how to treat."""


def read_kudu(lines: Iterable[str]) -> Iterator[Step]:
    """Read trace_kudu_core.log, which Kudu's tracer writes as instructions commit.

    Its line for an interrupt says nothing about it. The bench adds another line, as read_wren's,
    which comes earlier: when the core chooses the interrupt. For the start of debug mode there is
    only the bench's line, and its place is before the first instruction there."""
    page = CORES["kudu"].debug_memory
    assert page is not None
    chosen: deque = deque()
    for n, line in enumerate(lines, 1):
        if n == 1:
            continue  # the headings
        fields = line.rstrip("\n").split("\t", 4)
        if line.startswith("N "):
            _, pending, cause, pc = line.split()
            chosen.append(
                Step(int(pc, 16),
                     None,
                     True,
                     cause=int(cause),
                     pending=int(pending, 16)))
            continue
        if line.startswith("D "):
            _, cause, pc = line.split()
            chosen.append(
                Step(int(pc, 16), None, True, cause=int(cause), debug=True))
            continue
        if not line.endswith("\n"):
            raise TraceError(f"line {n}: cut off")
        if "==>" in line:
            if not chosen:
                raise TraceError(f"line {n}: not known which interrupt")
            yield chosen.popleft()
            continue
        if len(fields) < 5:
            raise TraceError(f"line {n}: too short")
        pc, insn, text = int(fields[2], 16), int(fields[3], 16), fields[4]
        if pc == page + 0x800 and chosen and chosen[0].debug:
            yield chosen.popleft()
        if "-->" in text:
            yield Step(pc, insn, True)
            continue
        step = Step(pc, insn, False)
        # After a value there may be "+0x...", its capability half: 0 here.
        found = re.search(r"\bx(\d+)=0x([0-9a-f]{8})", text)
        if found and int(found[1]):
            step = step._replace(writes=((int(found[1]), int(found[2], 16)), ))
        found = re.search(
            r"\bPA:0x([0-9a-f]{8}) (load|store):0x(\?*)([0-9a-f]+)", text)
        if found:
            addr = int(found[1], 16)
            if found[2] == "load":
                step = step._replace(loads=(addr, ))
            else:
                step = step._replace(stores=((addr, len(found[4]) // 2,
                                              int(found[4], 16)), ))
        yield step


def read_wren(lines: Iterable[str]) -> Iterator[Step]:
    """Read the traces of our own tracers, described in rv_core_vexii/dv/vexii_tracer.sv, and of
    ../spike/spike_trace.cc."""
    for n, line in enumerate(lines, 1):
        if not line.endswith("\n"):
            raise TraceError(f"line {n}: cut off")
        kind, *fields = line.split()
        if kind == "N" and len(fields) in (2, 3):
            yield Step(int(fields[2], 16) if len(fields) == 3 else 0,
                       None,
                       True,
                       cause=int(fields[1]),
                       pending=int(fields[0], 16))
            continue
        if kind == "D" and len(fields) == 1:
            yield Step(0, None, True, cause=int(fields[0]), debug=True)
            continue
        if kind == "F" and len(fields) == 1:
            yield Step(int(fields[0], 16), None, True)
            continue
        if kind not in ("I", "T") or len(fields) < 2:
            raise TraceError(f"line {n}: {line.strip()}")
        step = Step(int(fields[0], 16), int(fields[1], 16), kind == "T")
        rest = iter(fields[2:] if kind == "I" else [])
        for field in rest:
            if field == "...":
                step = step._replace(partial=True)
                break
            if field == "load":
                step = step._replace(loads=(*step.loads, int(next(rest), 16)))
            elif field == "store":
                addr, size, data = next(rest), next(rest), next(rest)
                step = step._replace(stores=(*step.stores, (int(addr, 16),
                                                            int(size),
                                                            int(data, 16))))
            else:
                number, data = field[1:].split("=")
                step = step._replace(writes=(*step.writes, (int(number),
                                                            int(data, 16))))
        yield step


def mark_parts(steps: Iterable[Step]) -> Iterator[Step]:
    """Set partial in the steps of a Zcmp instruction, except for the last one.

    For the traces that have a line for each access and register of it, all with its address, and
    the instruction itself or the 32-bit ones that it stands for. What comes before an interrupt
    that returns to the same address is a part too: only a jump can go to itself."""
    jumps = (0x63, 0x67, 0x6F, 0x73)  # with mret
    last: Optional[Step] = None
    for step in steps:
        if last:
            if (step.pc == last.pc and last.insn is not None and
                    not last.trap and
                (last.is_zcmp() or
                 last.insn & 3 == 3 and last.insn & 0x7F not in jumps)):
                last = last._replace(partial=True)
            yield last
        last = step
    if last:
        yield last


def read_sail(lines: Iterable[str]) -> Iterator[Step]:
    """Read Sail's text trace (--trace-instr --trace-gpr --trace-mem --trace-exception)."""
    step = None
    for n, line in enumerate(lines, 1):
        found = re.match(r"\[\d+\] \[\w+\]: 0x(\w+) \(0x(\w+)\)", line)
        if found:
            if step:
                yield step
            step = Step(int(found[1], 16), int(found[2], 16), False)
            continue
        found = re.match(r"handling (exc|int)#(\S+) .*\| tval=0x(\w+)", line)
        if found:
            if found[1] == "int":
                raise TraceError(f"line {n}: an interrupt")
            if found[2].startswith("fetch-"):
                if step:
                    yield step
                step = Step(int(found[3], 16), None, True)
            elif step:
                step = Step(step.pc, step.insn, True)
            continue
        if not step:
            continue
        found = re.match(r"x(\d+) <- 0x(\w+)", line)
        if found:
            step = step._replace(writes=(*step.writes, (int(found[1]),
                                                        int(found[2], 16))))
            continue
        found = re.match(r"mem\[([RW]),0x(\w+)\] (?:<-|->) 0x(\w+)", line)
        if found:
            # A misaligned access can come in parts, the lowest address first.
            addr, size = int(found[2], 16), len(found[3]) // 2
            data = int(found[3], 16)
            if found[1] == "R":
                if not step.loads or step.is_zcmp():
                    step = step._replace(loads=(*step.loads, addr))
            elif not step.stores or step.is_zcmp():
                step = step._replace(stores=(*step.stores, (addr, size, data)))
            else:
                first, done, low = step.stores[0]
                if addr != first + done:
                    raise TraceError(f"line {n}: parts of a store in disorder")
                step = step._replace(stores=((first, done + size,
                                              low | data << 8 * done), ))
    if step:
        yield step


def difference(core: Step, sail: Step, model: str = "Sail") -> str:
    """What differs between the two steps, or an empty string."""
    if core.debug or sail.debug:
        if core.debug != sail.debug:
            return f"only {'the core' if core.debug else model} starts debug mode"
        return "" if core.cause == sail.cause else "why debug mode starts"
    if core.cause is not None or sail.cause is not None:
        if sail.cause is None:
            return f"only the core takes an interrupt, {model} doesn't"
        if core.cause is None:
            return f"only {model} takes an interrupt"
        return "" if core.cause == sail.cause else "which interrupt is taken"
    if sail.insn is None:
        # Sail gives the address that failed: the instruction's, or its second half's.
        if not core.trap:
            return f"only {model}'s fetch fails"
        return "" if sail.pc in (core.pc, core.pc + 2) else "address"
    if core.pc != sail.pc:
        return "address"
    if core.trap != sail.trap:
        return "only the core traps" if core.trap else f"only {model} traps"
    # Kudu shows the 32-bit instructions that a Zcmp instruction stands for.
    if core.insn != sail.insn and not (sail.is_zcmp() and core.insn is not None
                                       and core.insn & 3 == 3):
        return "instruction"
    if core.trap:
        return ""
    # The steps of a Zcmp instruction can come in any order.
    if sorted(core.writes) != sorted(sail.writes):
        return "register write"
    if sorted(core.loads) != sorted(sail.loads):
        return "load address"
    if sorted(core.stores) != sorted(sail.stores):
        return "store"
    return ""


def whole(steps: Iterable[Step]) -> Iterator[Step]:
    """Put the parts of a Zcmp instruction together, where the trace says what is a part.

    If an interrupt comes before the last part, the instruction starts again later. What it did
    until then is returned with partial set."""
    parts: Optional[Step] = None
    for step in steps:
        if parts and (step.cause is not None or step.pc != parts.pc):
            yield parts
            parts = None
        if parts:
            step = step._replace(writes=parts.writes + step.writes,
                                 loads=parts.loads + step.loads,
                                 stores=parts.stores + step.stores)
        if step.partial:
            parts = step
        else:
            yield step
            parts = None
    if parts:
        yield parts


def interrupts(core: Iterable[Step],
               exit_addr: int) -> Iterator[Tuple[int, Step]]:
    """Each interrupt and debug request, and how many instructions the core finished before it.

    Up to the store to exit_addr: later the bench breaks things."""
    count = 0
    for step in whole(core):
        if step.cause is not None:
            yield count, step
        elif any(addr == exit_addr for addr, _, _ in step.stores):
            return
        elif not step.partial:
            count += 1


def bad_part(part: Step, full: Step) -> str:
    """What the part of a Zcmp instruction before an interrupt did that it may not do.

    It may do some of the accesses of the whole one, and load registers, as it does all of that
    again. Nothing else may have changed: not the stack pointer, and not one register of a double
    move."""
    # Where the trace shows 32-bit instructions, they are different ones of one Zcmp instruction.
    if part.insn != full.insn and (part.is_zcmp() or full.is_zcmp()):
        return "instruction"
    if not set(part.writes) <= set(full.writes) or any(
            number == 2
            for number, _ in part.writes) or (part.writes and not full.loads):
        return "register write"
    if not set(part.loads) <= set(full.loads):
        return "load address"
    return "" if set(part.stores) <= set(full.stores) else "store"


def merged(steps: Iterator[Step], first: Step,
           pc: int) -> Tuple[Step, Optional[Step]]:
    """The steps of a Zcmp instruction as one, and the step after it."""
    whole = first
    while not whole.trap:
        step = next(steps, None)
        if step is None or step.pc != pc or step.cause is not None:
            return whole, step
        whole = Step(pc, whole.insn, step.trap, whole.writes + step.writes,
                     whole.loads + step.loads, whole.stores + step.stores)
    return whole, None


class Mismatch(Exception):
    """The first difference: what differs, and the instructions around it."""

    def __init__(self, what: str, detail: str) -> None:
        super().__init__(detail)
        self.what = what


def compare(core: Iterator[Step],
            sail: Iterator[Step],
            exit_addr: int,
            context: int,
            model: str = "Sail") -> Counter:
    """Compare up to the store to exit_addr. Returns how much of each kind there was.

    model is the name of the one that wrote the trace sail."""
    count: Counter = Counter()
    last: deque = deque(maxlen=context)
    registers: Dict[int, int] = {}
    waiting: Optional[Step] = None
    core = whole(core)
    parts: list[Step] = []  # of Zcmp instructions that an interrupt stopped
    after_zcmp = in_debug = False
    # Register and value in the model and in the core, after an allowed difference in mtval
    other_mtval: Optional[Tuple[Tuple[int, int], Tuple[int, int]]] = None
    while True:
        core_step = waiting or next(core, None)
        waiting = None
        if core_step is None:
            break
        if core_step.partial:
            parts.append(core_step)
            last.append(core_step)
            count["interrupted Zcmp instructions"] += 1
            continue
        sail_step = next(sail, None)
        n = count["instructions"]
        if sail_step is None:
            raise Mismatch(f"{model}'s trace ends",
                           f"{model}'s trace ends after {n} instructions")
        if core_step.cause is None:
            count["instructions"] += 1
        else:
            count["debug requests" if core_step.debug else "interrupts"] += 1
        # Exit code 0x100 resets the core, which may be too early for its trace. The part up to
        # there is compared.
        if (exit_addr, 4, 0x100) in sail_step.stores:
            return count
        if sail_step.is_zcmp() and core_step.pc == sail_step.pc:
            core_step, waiting = merged(core, core_step, core_step.pc)
        # Allowed: mtval, when the trap handler reads it, is the address of another access of the
        # same Zcmp instruction. They can be done in any order.
        if (after_zcmp and core_step.pc == sail_step.pc and
                sail_step.insn is not None and
                sail_step.insn & 0xFFF0007F == 0x34300073 and
                len(core_step.writes) == len(sail_step.writes) == 1):
            (number, data), wrong = sail_step.writes[0], core_step.writes[0][1]
            if data != wrong and data % 4 == wrong % 4 and abs(data -
                                                               wrong) <= 48:
                sail_step = sail_step._replace(writes=((number, wrong), ))
                count["allowed: other access of a push or pop"] += 1
                other_mtval = (number, data), (number, wrong)
        # The debug code saves that register and gets it back.
        if (in_debug and other_mtval and
                sail_step.writes == (other_mtval[0], ) and
                core_step.writes == (other_mtval[1], )):
            sail_step = sail_step._replace(writes=core_step.writes)
        # An exception in debug mode changes no CSR.
        if sail_step.debug:
            in_debug = True
        elif sail_step.insn == 0x7B200073 and not sail_step.trap:  # dret
            in_debug = False
        elif sail_step.trap and not in_debug:
            after_zcmp = sail_step.is_zcmp()
        # Allowed: only one of them shows a write that changes nothing. Kudu
        # doesn't do the write of a compressed hint, such as c.addi with 0.
        if not core_step.writes and len(sail_step.writes) == 1:
            number, data = sail_step.writes[0]
            if registers.get(number) == data:
                sail_step = sail_step._replace(writes=())
                count["allowed: write without effect"] += 1
        what = difference(core_step, sail_step, model)
        # An interrupted one starts again after the handler, unless that is interrupted too.
        if not what and core_step.cause is None:
            for part in parts:
                # If it traps now, it isn't complete here either.
                if part.pc == core_step.pc and not core_step.trap:
                    # Any other instruction that runs again had finished.
                    bad = (bad_part(part, core_step)
                           if sail_step.is_zcmp() else "done twice")
                    what = what or (bad and f"{bad}, before an interrupt")
            parts = [x for x in parts if x.pc != core_step.pc]
        registers.update(core_step.writes)
        if what:
            before = "\n".join(f"        {step}" for step in last)
            raise Mismatch(
                what, f"instruction {n + 1}: {what}\n{before}\n"
                f"  core: {core_step}\n  {model}: {sail_step}")
        last.append(core_step)
        count["register writes"] += len(core_step.writes)
        count["loads"] += len(core_step.loads)
        count["stores"] += len(core_step.stores)
        count["traps"] += core_step.trap and core_step.cause is None
        if any(addr == exit_addr for addr, _, _ in core_step.stores):
            return count
    raise Mismatch(
        "the core's trace ends",
        f"the core's trace ends after {count['instructions']} instructions, "
        "before the program's end")


READERS = {
    "ibex": read_wren,
    "kudu": lambda lines: mark_parts(read_kudu(lines)),
    "vexii": lambda lines: mark_parts(read_wren(lines))
}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("core", choices=sorted(READERS))
    parser.add_argument("core_trace", type=argparse.FileType("r"))
    parser.add_argument("sail_trace", type=argparse.FileType("r"))
    parser.add_argument("--spike",
                        action="store_true",
                        help="the second trace is spike_trace's, not Sail's")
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
    read_model = read_wren if args.spike else read_sail
    try:
        count = compare(READERS[args.core](args.core_trace),
                        read_model(args.sail_trace), args.exit or
                        CORES[args.core].exit_addr, args.context,
                        "Spike" if args.spike else "Sail")
        print(", ".join(f"{n} {name}" for name, n in count.items()))
    except Mismatch as mismatch:
        sys.exit(str(mismatch))
    except TraceError as error:
        sys.exit(f"trace: {error}")


if __name__ == "__main__":
    main()
