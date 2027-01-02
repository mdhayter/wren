# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""What run.py and gen.py have to know about each core and its unit test."""

from dataclasses import dataclass, field


@dataclass(frozen=True)
class Core:
    name: str
    # The bench's memories, as in its bench.S. The program is in the first one.
    mem: int
    mem_bytes: int
    slow: int
    # Where the bus answers with an error, but where the core's own address map has something
    nowhere: tuple[int, int]
    exit_addr: int  # the bench's exit code
    # Its options for each run of a program, with a name
    runs: dict[str, list[str]]
    # Files that the model is made from, relative to hw/ip
    sources: list[str]
    # Where the second 32 KiB of the program are too: the core starts there after a reset
    boot_alias: int | None = None
    # The debug module's memory (4 KiB). Sail doesn't have it, so programs must not reach it.
    debug_memory: int | None = None
    # Does the core run code there in debug mode, for programs with debug requests?
    debug_code: bool = False
    # mstatus.MPRV counts in debug mode too, although dcsr.mprven is 0: a fault,
    # lowRISC/ibex issue 2474
    debug_mprv: bool = False
    # A store that isn't within a word is two, and one can be done when the PMP denies the other
    half_stores: bool = False
    # core_dv/test_<name>.S, those that Sail can run
    tests: tuple[str,
                 ...] = ("zcb", "zbk", "minstret", "pmp", "smepmp", "zcmp")
    # The modes of mtvec that it has, for programs with interrupts (run.py --interrupts)
    mtvec_modes: tuple[str, ...] = ("direct", "vectored")
    # CSRs that random programs leave out for this core, with the reason
    csrs_left_out: dict[int, str] = field(default_factory=dict)
    # The same for instructions: mask, value, reason
    insns_left_out: list[tuple[int, int, str]] = field(default_factory=list)


CORES = {
    core.name: core
    for core in [
        Core(
            name="ibex",
            mem=0x80000000,
            mem_bytes=0x40000,
            slow=0xA0000000,
            nowhere=(0x90000000, 0x9FFFF000),
            exit_addr=0x83800210,
            runs={
                f"cache={cache} stall={stall}%":
                [f"+icache={cache}", f"+stall={stall}"]
                for cache in (0, 1)
                for stall in (0, 40)
            },
            sources=["rv_core_ibex"],
            debug_memory=0x80030000,
            debug_code=True,
            debug_mprv=True,
            half_stores=True,
            mtvec_modes=("vectored", ),
            insns_left_out=[
                # RV32BOTEarlGrey has instructions that never came out of the draft. All others
                # agree with Sail's.
                (0x0400307F, 0x04001033, "fsl, fsr, cmix, cmov"),
                (0xEE00307F, 0x08001033, "shfl, unshfl"),
                (0xFE00307F, 0x20001033, "slo, sro"),
                (0xFE00707F, 0x28005033, "gorc"),
                (0xFE00707F, 0x68005033, "grev"),
                (0xFE00707F, 0x28006033, "xperm.h"),
                (0xFE00707F, 0x48004033, "packu"),
                (0xFE00707F, 0x48007033, "bfp"),
                (0x0000307F, 0x00001013,
                 "the same with an immediate, and reserved shifts by 32 or more"
                 ),
            ],
            csrs_left_out={
                0x320: "mcountinhibit: has bits for the event counters",
                0x301: "misa: bit X is set, for the draft instructions",
                0x304: "mie: has bits for the fast interrupts",
                0x342: "mcause: keeps the values that Sail turns into 0",
                **{
                    n: "the event counters"
                    for n in [
                        *range(0x323, 0x340), *range(0xB03, 0xB20), *range(
                            0xB83, 0xBA0)
                    ]
                },
                **{
                    n: "debug triggers"
                    for n in [0x5A8, *range(0x7A0, 0x7B0)]
                },
                0x7C0: "cpuctrlsts, the core's own",
                0x7C1: "secureseed, the core's own",
            },
        ),
        Core(
            name="kudu",
            mem=0x80000000,
            mem_bytes=0x40000,
            slow=0xA0000000,
            nowhere=(0x90000000, 0x9FFFF000),
            exit_addr=0x83800210,
            debug_memory=0x80030000,
            debug_code=True,
            half_stores=True,
            mtvec_modes=("direct", ),
            runs={
                f"cache={cache} stall={stall}%":
                [f"+icache={cache}", f"+stall={stall}"]
                for cache in (0, 1)
                for stall in (0, 40)
            },
            sources=[
                "rv_core_kudu", "kudu_icache", "../vendor/microsoft_kudu"
            ],
            csrs_left_out={
                0x320:
                "mcountinhibit: bits of missing counters read 1, in Sail 0",
            },
        ),
        Core(
            name="vexii",
            mem=0x10000000,
            mem_bytes=0x20000,
            slow=0x20000000,
            nowhere=(0x44000000, 0x4FFFF000),
            exit_addr=0x43800210,
            runs={
                f"stall={stall}%": [f"+stall={stall}"]
                for stall in (0, 20, 40, 70)
            },
            sources=["rv_core_vexii", "../vendor/vexiiriscv"],
            boot_alias=0x8000,
            debug_memory=0x10000,
            # Not minstret: the core doesn't count the instruction that stops the counter. That is
            # allowed, but Sail counts it.
            tests=("zcb", "zbk", "pmp", "smepmp", "zcmp"),
            insns_left_out=[
                # Immediate shifts by 32 or more, reserved on RV32: the core shifts by the low five
                # bits. All its other encodings agree with Sail's.
                (0x0200307F, 0x02001013,
                 "slli, srli, srai, rori, and Zbs with an immediate"),
                (0xF003, 0x1002, "c.slli"),
                (0xF803, 0x9001, "c.srli and c.srai"),
            ],
            csrs_left_out={
                0x306:
                "mcounteren, and what it allows: Sail has these only with a timer",
                **{
                    n: "the counters for user mode, as mcounteren"
                    for n in [*range(0xC00, 0xC20), *range(0xC80, 0xCA0)]
                },
                0x320: "mcountinhibit: has bits for the two event counters",
                **{
                    n: "the two event counters"
                    for n in [0x323, 0x324, 0xB03, 0xB04, 0xB83, 0xB84]
                },
                **{
                    n: "mhpmeventh, for counter overflow, which Sail has off"
                    for n in range(0x723, 0x740)
                },
                0x312: "medelegh, which reads 0",
                0x313: "midelegh, which reads 0",
                0x7FF: "the core's own",
                0xFB0: "mtopi, which reads 0",
            },
        ),
    ]
}
