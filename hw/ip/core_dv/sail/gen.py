#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Write a random test program in assembly, for a core and for Sail (run.py).

The same seed always gives the same program. It is a list of chunks of a few instructions, and each
chunk depends only on the seed and its number, so that run.py can leave out any of them.

A program never does what the architecture leaves open and the core and Sail do differently: see
"What the programs leave out" below. Then every difference that compare.py finds needs a reason.
"""

import argparse
import random
import sys
from collections.abc import Callable

from cores import CORES, Core

# Registers with a fixed use. Random instructions write only registers of the program's pool.
#   x1 return address    x2 and x8 the data in fast memory    x9 the data in slow memory
#   x3 loop counter      x4 where to go on after a fetch error
#   x30, x31 the trap handler's, and addresses that are used at once
POOL_LOW = [10, 11, 12, 13, 14, 15]  # which most compressed instructions need
POOL_HIGH = [5, 6, 7, *range(16, 30)]
DATA_START = 0x18000  # in the program; code and constants come before
DATA_BYTES = 0x1000  # x2 and x8 point into its middle
SLOW_BYTES = 0x200

REG3 = """add sub sll slt sltu xor srl sra or and mul mulh mulhsu mulhu div divu rem remu
    sh1add sh2add sh3add andn orn xnor max maxu min minu rol ror clmul clmulh clmulr
    bclr bext binv bset pack packh xperm4 xperm8""".split()
REG2 = "clz ctz cpop sext.b sext.h zext.h orc.b rev8 brev8 zip unzip not neg mv".split(
)
IMM12 = "addi slti sltiu xori ori andi".split()
IMM5 = "slli srli srai rori bclri bexti binvi bseti".split()
BRANCHES = "beq bne blt bge bltu bgeu".split()
ACCESSES = {
    "lb": 1,
    "lbu": 1,
    "lh": 2,
    "lhu": 2,
    "lw": 4,
    "sb": 1,
    "sh": 2,
    "sw": 4
}

VALUES = [
    0, 1, 2, 3, 4, 31, 32, 33, 0x7F, 0x80, 0xFF, 0x7FFF, 0x8000, 0xFFFF,
    0x10000, 0x7FFFFFFF, 0x80000000, 0x80000001, 0xFFFF8000, 0xFFFFFF80,
    0xFFFFFFFE, 0xFFFFFFFF
]

# What the programs leave out. Each of these is allowed by the architecture, or is something that
# Sail doesn't have, unless the comment says otherwise.
CSRS_LEFT_OUT = {
    0x305: "mtvec: the trap handler's address",
    0x344: "mip: also has the state of interrupt inputs",
    0xB00: "mcycle: counts time",
    0xB80: "mcycleh: counts time",
    **{
        n: "the debugger's triggers, which Sail doesn't have"
        for n in range(0x7A0, 0x7B0)
    },
    **{
        n: "the core's own"
        for n in range(0x7C0, 0x800)
    },
}
# The bits that programs write in registers with fields; the others differ or have an effect.
CSR_VALUES: dict[str, tuple[int, Callable[[random.Random], int]]] = {
    "mscratch": (0x340, lambda r: value(r)),
    "mepc": (0x341, lambda r: value(r)),
    "mtval": (0x343, lambda r: value(r)),
    "minstret": (0xB02, lambda r: value(r)),
    "minstreth": (0xB82, lambda r: value(r)),
    "misa": (0x301, lambda r: value(r)),  # read only
    # These only read 0.
    "menvcfg": (0x30A, lambda r: value(r)),
    "menvcfgh": (0x31A, lambda r: value(r)),
    "mstatush": (0x310, lambda r: value(r)),
    "mhpmevent31": (0x33F, lambda r: value(r)),
    "mhpmcounter31": (0xB1F, lambda r: value(r)),
    "mhpmcounter31h": (0xB9F, lambda r: value(r)),
    # Causes that exist: Kudu keeps the low five bits of any value, Sail only a valid cause.
    "mcause": (0x342, lambda r: r.choice([0, 1, 2, 3, 4, 5, 6, 7, 8, 11])),
    # Other interrupts, from bit 12 on, are the core's own. No interrupt is ever pending.
    "mie": (0x304, lambda r: value(r) & 0xFFF),
    # MIE, MPIE and TW, with MPP 0 or 3: a value for MPP that the core doesn't have gives machine
    # mode in Kudu and user mode in Sail. MPRV would let loads fail in the trap handler; it has
    # chunks of its own.
    "mstatus": (0x300, lambda r:
                (value(r) & 0x200088) | r.choice([0, 0x1800])),
}


def value(r: random.Random) -> int:
    kind = r.randrange(4)
    if kind == 0:
        return r.choice(VALUES)
    if kind == 1:
        return 1 << r.randrange(32)
    if kind == 2:
        return r.randrange(-64, 64) & 0xFFFFFFFF
    return r.getrandbits(32)


def irq_enables(r: random.Random) -> int:
    """For mie: software, timer and external"""
    return r.choice(
        [0x888, 0x888, 0x888, 0x880, 0x808, 0x088, 0x800, 0x80, 8, 0])


def irq_later(r: random.Random, debug: bool = False) -> int:
    """For the bench's register: levels in bits 3:0, and in how many cycles from bit 4 on. Bit 3
    is a debug request."""
    levels = r.randrange(8) | (8 * (r.randrange(3) == 0) if debug else 0)
    return levels | r.randrange(1, r.choice([4, 30, 30, 100, 400])) << 4


class Chunk:
    """Lines to put before and after the items, each of which can be left out."""

    def __init__(self,
                 items: list[str],
                 before: str = "",
                 after: str = "") -> None:
        self.items, self.before, self.after = items, before, after


class Generator:

    def __init__(self,
                 seed: int,
                 core: Core,
                 interrupts: bool = False,
                 debug: bool = False) -> None:
        self.seed, self.core, self.interrupts = seed, core, interrupts
        self.debug = debug
        r = random.Random(f"{seed}")
        # Few registers, so that instructions depend on each other
        self.rvc = True
        self.pool = r.sample(POOL_LOW, r.randint(2, 6)) + r.sample(
            POOL_HIGH, r.randint(1, 6))
        self.r = r
        # Half of the programs have random PMP rules, half of those with mseccfg.MML set.
        self.pmp = r.choice(["", "", "rules", "mml"])
        self.all_open = r.randrange(2) == 0  # a last rule for all addresses
        self.start_mseccfg = 2 | (4 if r.randrange(4) else 0)

    def reg(self) -> str:
        """A register to read."""
        if self.r.randrange(12) == 0:
            return f"x{self.r.choice([0, 1, 2, 3, 8, 9])}"
        return f"x{self.r.choice(self.pool)}"

    def dest(self) -> str:
        return "x0" if self.r.randrange(
            40) == 0 else f"x{self.r.choice(self.pool)}"

    def alu(self) -> str:
        r = self.r
        kind = r.randrange(10)
        rd, rs1, rs2 = self.dest(), self.reg(), self.reg()
        if r.randrange(3) == 0:
            rs1 = rd  # what compressed instructions need
        if kind < 5:
            return f"{r.choice(REG3)} {rd}, {rs1}, {rs2}"
        if kind == 5:
            return f"{r.choice(REG2)} {rd}, {rs1}"
        if kind == 6:
            return f"{r.choice(IMM5)} {rd}, {rs1}, {r.randrange(32)}"
        if kind == 7:
            return f"li {rd}, {value(r):#x}"
        if kind == 8:
            return f"{r.choice(['lui', 'auipc'])} {rd}, {r.getrandbits(20):#x}"
        imm = r.choice([r.randrange(-32, 32), r.randrange(-2048, 2048), 255])
        return f"{r.choice(IMM12)} {rd}, {rs1}, {imm}"

    def access(self) -> str:
        r = self.r
        op, size = r.choice(list(ACCESSES.items()))
        base, limit = r.choice([("x8", DATA_BYTES // 2),
                                ("x2", DATA_BYTES // 2),
                                ("x9", SLOW_BYTES // 2)])
        offset = r.choice([
            r.randrange(4),
            r.randrange(0, 128, 4),
            r.randrange(-limit, limit),
            r.randrange(-8, 24)
        ])
        offset = min(offset, limit - size)
        if r.randrange(3):
            offset -= offset % size  # misaligned less often
        words = ""
        if op[0] == "s" and offset % 4 + size > 4 and self.pmp and self.core.half_stores:
            # When a rule denies one half, the other may have been stored or not. Give both words a
            # known value, but not where a trap leaves the chunk.
            if self.trap_leaves:
                offset -= offset % 4
            else:
                low = offset - offset % 4
                words = f"\n  sw x0, {low}({base})\n  sw x0, {low + 4}({base})"
        return f"{op} {self.dest() if op[0] == 'l' else self.reg()}, {offset}({base}){words}"

    def compressed(self) -> str:
        """Those that the assembler rarely makes by itself: Zcb, and some that need offset 0."""
        r = self.r
        low = [n for n in self.pool if n in POOL_LOW]
        rd, rs2, base = f"x{r.choice(low)}", f"x{r.choice(low)}", r.choice(
            ["x8", "x9"])
        kind = r.randrange(4)
        if kind == 0:
            return f"{r.choice(['c.lbu', 'c.sb'])} {rd}, {r.randrange(4)}({base})"
        if kind == 1:
            return f"{r.choice(['c.lhu', 'c.lh', 'c.sh'])} {rd}, {r.choice([0, 2])}({base})"
        if kind == 2:
            return f"c.{r.choice(['zext.b', 'sext.b', 'zext.h', 'sext.h', 'not'])} {rd}"
        return f"c.{r.choice(['mul', 'sub', 'xor', 'or', 'and', 'mv', 'add'])} {rd}, {rs2}"

    def simple(self) -> str:
        kind = self.r.randrange(8)
        if kind == 0 and self.rvc:
            return self.compressed()
        return self.access() if kind < 3 else self.alu()

    def simples(self, most: int) -> list[str]:
        return [self.simple() for _ in range(self.r.randint(1, most))]

    def forward(self) -> Chunk:
        r = self.r
        jump = f"{r.choice(BRANCHES)} {self.reg()}, {self.reg()}, 1f"
        if r.randrange(6) == 0:
            jump = "j 1f"
        elif r.randrange(4) == 0:
            jump = f"{r.choice(['beqz', 'bnez'])} x{r.choice(self.pool)}, 1f"
        return Chunk(self.simples(5), jump, "1:")

    def loop(self) -> Chunk:
        return Chunk(self.simples(6), f"li x3, {self.r.randint(2, 12)}\n1:",
                     "addi x3, x3, -1\n  bnez x3, 1b")

    def call(self) -> Chunk:
        far = self.r.randrange(2)
        call = "la x30, 1b\n  jalr x1, 0(x30)" if far else "jal x1, 1b"
        return Chunk(self.simples(5), "j 2f\n1:", f"ret\n2:\n  {call}")

    def csr(self) -> Chunk:
        r = self.r
        items = []
        for _ in range(r.randint(1, 4)):
            name = r.choice([
                name for name, (number, _) in CSR_VALUES.items()
                if number not in self.core.csrs_left_out and
                not (self.interrupts and name == "mscratch")
            ])
            op = r.choice(["csrrw", "csrrs", "csrrc"])
            source = r.choice(self.pool)
            if name in ("mcause", "mstatus"):
                op = "csrrw"  # the other two could make a value that the programs leave out
            immediate = r.randrange(32)
            if op != "csrrw" and r.randrange(4) == 0:
                items.append(f"{op} {self.dest()}, {name}, x0")
            elif name not in ("mcause", "mstatus") and r.randrange(4) == 0:
                items.append(f"{op}i {self.dest()}, {name}, {immediate}")
            else:
                items.append(f"li x{source}, {CSR_VALUES[name][1](r):#x}\n"
                             f"  {op} {self.dest()}, {name}, x{source}")
            items += self.simples(2) if r.randrange(2) else []
        return Chunk(items)

    def any_csr(self) -> Chunk:
        """Reads: most of the 4096 numbers have no register and trap."""
        left_out = CSRS_LEFT_OUT | self.core.csrs_left_out
        numbers = [n for n in range(4096) if n not in left_out]
        known = [
            0x300, 0x301, 0x304, 0x306, 0x340, 0x341, 0x342, 0x343, 0xB02,
            0xB82, 0xF11, 0xF12, 0xF13, 0xF14, 0xF15, 0x30A, 0x310, 0x31A,
            0x323, 0x33F, 0xB03, 0xB1F, 0xB83, 0xB9F, 0xC00, 0xC02, 0x180,
            0x7B0
        ]
        known = [n for n in known if n not in left_out]
        return Chunk([
            f"csrr {self.dest()}, {self.r.choice(self.r.choice([numbers, known])):#x}"
            for _ in range(self.r.randint(1, 3))
        ])

    def raw_word(self) -> tuple[int, int]:
        """The number of bytes, and an instruction that may well be illegal, but never harmful."""
        r = self.r
        rd, word = r.choice(self.pool), r.getrandbits(32)
        kind = r.randrange(6)
        if kind < 2:  # any function of the ordinary groups
            opcode = r.choice([0x13, 0x33])
            word = word & ~0xFFF | rd << 7 | opcode
            if r.randrange(2):  # close to those that exist
                word = word & 0x01FFFFFF | r.choice(
                    [0, 1, 4, 5, 7, 0x10, 0x14, 0x20, 0x24, 0x30, 0x34]) << 25
            return 4, word
        if kind == 2:  # groups that the core doesn't have
            opcode = r.choice([
                0x07, 0x0B, 0x1B, 0x27, 0x2B, 0x2F, 0x3B, 0x43, 0x47, 0x4B,
                0x4F, 0x53, 0x57, 0x5B, 0x6B, 0x77, 0x7B, 0x1F, 0x3F, 0x5F,
                0x7F
            ])
            return 4, word & ~0x7F | opcode
        if kind == 3:  # wrong widths of loads, stores and branches, jalr and fences
            opcode, funct3 = r.choice([(0x03, 3), (0x03, 6), (0x03, 7),
                                       (0x23, 3), (0x23, 4), (0x23, 5),
                                       (0x23, 6), (0x23, 7), (0x63, 2),
                                       (0x63, 3), (0x67, 1), (0x67, 5),
                                       (0x67, 7), (0x0F, 3), (0x0F, 5)])
            return 4, word & ~0x707F | funct3 << 12 | opcode
        if kind == 4:  # ecall, ebreak and what looks like them, or funct3 4
            word = r.choice([
                0x00000073, 0x00100073, word & ~0x707F | 0x73,
                word & ~0x707F | 0x4073, (1 << r.randrange(7, 32)) & ~0x7000 |
                r.choice([0x73, 0x100073])
            ])
            if word in (0x10500073, 0x30200073, 0x7B200073):  # wfi, mret, dret
                word = 0x73
            return 4, word
        half = r.getrandbits(16)  # compressed, with rd in the pool
        group = r.randrange(5)
        low = r.choice([n for n in self.pool if n in POOL_LOW]) - 8
        if group == 0:  # c.addi4spn, with 0 reserved
            half = half & 0x1FE0 & r.choice([0xFFFF, 0]) | low << 2
        elif group == 1:  # c.addi, c.li, c.lui
            half = half & 0x107C & r.choice(
                [0xFFFF, 0]) | rd << 7 | 1 | r.choice([0, 2, 3]) << 13
        elif group == 2:  # c.srli, c.and, c.mul and so on
            half = half & 0x1C7C | low << 7 | 0x8001
        elif group == 3:  # c.slli
            half = half & 0x107C | rd << 7 | 2
        else:  # c.mv, c.add, c.ebreak
            half = r.choice([
                half & 0x1000 | rd << 7 | r.randrange(1, 32) << 2 | 0x8002,
                0x9002, 0
            ])
        return 2, half

    def raw(self) -> str:
        while True:
            size, word = self.raw_word()
            if not any(word & mask == match
                       for mask, match, _ in self.core.insns_left_out):
                return f".half {word:#06x}" if size == 2 else \
                    f".half {word & 0xFFFF:#06x}, {word >> 16:#06x}"

    def raws(self) -> Chunk:
        return Chunk([self.raw() for _ in range(self.r.randint(1, 4))])

    def bad_access(self) -> Chunk:
        """Loads and stores where nothing is, or just outside the memory."""
        r = self.r
        start, end = self.core.mem, self.core.mem + self.core.mem_bytes
        address = r.choice([
            r.randrange(0x90000000, 0x9FFFF000), end + r.randrange(0, 256, 4),
            start - 256 + r.randrange(0, 252, 4), 0, 0xFFFFFFFC,
            r.randrange(*self.core.nowhere)
        ])
        op, size = r.choice(list(ACCESSES.items()))
        address -= address % size
        rd = self.dest() if op[0] == "l" else self.reg()
        return Chunk([f"li x30, {address:#x}\n  {op} {rd}, 0(x30)"] +
                     self.simples(2))

    def bad_jump(self) -> Chunk:
        """Fetches where nothing is, sometimes only for an instruction's second half."""
        start, end = self.core.mem, self.core.mem + self.core.mem_bytes
        address = self.r.choice([
            self.r.randrange(0x90000000, 0x9FFFF000), 0x40000000, 0,
            start - 256, end,
            self.r.randrange(*self.core.nowhere)
        ]) & ~1
        half = ""
        if self.r.randrange(
                3
        ) == 0:  # the memory's last half word, of a 32-bit instruction
            address = end - 2
            half = f"li x30, {address:#x}\n  li x31, 0x13\n  sh x31, 0(x30)\n  fence.i\n  "
        return Chunk([
            f"{half}la x4, 1f\n  li x30, {address:#x}\n  jalr x1, 0(x30)\n1:"
        ])

    def enter_user(self) -> str:
        """Go on at 1 in user mode.

        Between mepc and mret there may be no interrupt: MIE is off. mret sets it again if MPIE is
        set. Interrupts come in user mode without it too."""
        off = self.r.choice([0x1808, 0x1888]) if self.interrupts else 0x1800
        return f"li x30, {off:#x}\n  csrc mstatus, x30\n  la x30, 1f\n" \
            "  csrw mepc, x30\n  mret"

    def user(self) -> Chunk:
        r = self.r
        # With interrupts also long enough for the benches to notice one that isn't taken
        most = r.choice([6, 40]) if self.interrupts else 6
        items = self.simples(most) + [
            self.raw() for _ in range(r.randrange(2))
        ]
        names = ["mstatus", "mscratch"]
        if 0xC00 not in self.core.csrs_left_out:
            names += ["cycle", "instret"]
        items += [
            f"csrr {self.dest()}, {r.choice(names)}"
            for _ in range(r.randrange(2))
        ]
        items += ["mret"] if r.randrange(4) == 0 else []
        r.shuffle(items)
        return Chunk(items, f"{self.enter_user()}\n1:",
                     "li x31, USER_DONE\n  ecall")

    def changed_code(self) -> Chunk:
        """Write an instruction over another, and fence.i. The other one often runs before."""
        old, new = self.alu_word(), self.alu_word()
        return Chunk([
            f"li x3, 2\n1:\n  .option push\n  .option norvc\n  .balign 4\n"
            f"2: {old}\n  .option pop\n  la x30, 3f\n  lw x31, 0(x30)\n  la x30, 2b\n"
            f"  sw x31, 0(x30)\n  fence.i\n  addi x3, x3, -1\n  bnez x3, 1b\n  j 4f\n"
            f"  .option push\n  .option norvc\n  .balign 4\n3: {new}\n"
            f"  .option pop\n4:"
        ])

    def alu_word(self) -> str:
        """An instruction that the assembler never makes two of."""
        return f"{self.r.choice(REG3)} {self.dest()}, {self.reg()}, {self.reg()}"

    def mprv(self) -> Chunk:
        """Loads and stores in machine mode with the rights of user mode."""
        return Chunk(
            self.simples(6) + self.zcmp_items(1),
            "li x30, 0x1800\n  csrc mstatus, x30\n  li x30, 0x20000\n  csrs mstatus, x30",
            "li x30, 0x20000\n  csrc mstatus, x30")

    def config(self) -> int:
        """L, X, W and R of a rule."""
        r = self.r
        rwx = r.randrange(8)
        if self.pmp != "mml" and rwx & 3 == 2:
            rwx ^= 1  # W without R is reserved
        return rwx | r.choice([0, 0x80])

    def set_config(self, n: int, config: int) -> str:
        shift, name = n % 4 * 8, f"pmpcfg{n // 4}"
        return (
            f"li x30, {0xFF << shift:#x}\n  csrc {name}, x30\n"
            f"  li x30, {config << shift:#x}\n  csrrs {self.dest()}, {name}, x30\n"
            f"  csrr {self.dest()}, {name}")

    # Each part of the memory has four rules of its own, so that a rule from one address to
    # another (TOR) never covers the trap handler, or code that is still to come.
    def data_rule(self) -> str:
        r = self.r
        n = r.randrange(8)
        base = (self.core.mem + DATA_START +
                DATA_BYTES // 2 if n < 4 else self.core.slow + SLOW_BYTES // 2)
        n += 0 if n < 4 else 4
        mode = r.choice([1, 2, 3, 3] if n % 4 else [0, 2, 3])
        address = base + r.randrange(-64, 160, 4)
        lines = []
        if mode == 1:
            low = address - r.choice([-4, 0, 4, 8, 16, 60])
            lines.append(f"li x30, {low // 4:#x}\n  csrw pmpaddr{n - 1}, x30")
        word = address // 4
        if mode == 3:
            ones = (1 << r.randrange(6)) - 1  # 8 to 256 bytes
            word = word & ~(2 * ones + 1) | ones
        lines.append(
            f"li x30, {word:#x}\n  csrrw {self.dest()}, pmpaddr{n}, x30")
        lines.append(self.set_config(n, self.config() | mode << 3))
        if r.randrange(4) == 0:
            # For a moment the old rule has the new address, or the other way
            lines.reverse()
        return "\n  ".join(lines)

    def pmp_data(self) -> Chunk:
        r = self.r
        items = [self.data_rule() for _ in range(r.randint(1, 2))]
        items += self.simples(8) + self.zcmp_items(2)
        if r.randrange(10) == 0:
            items.append(r.choice(["csrci", "csrsi"]) + " mseccfg, 4")
        r.shuffle(items)
        return Chunk(items)

    def pmp_code(self) -> Chunk:
        """A rule for a part of the code that follows, which then runs in either mode."""
        r = self.r
        self.trap_leaves = True
        n = r.randrange(4, 8)
        mode = r.choice([1, 2, 3] if n % 4 else [2, 3])
        # First turn off this rule and its neighbours: their old settings with the new addresses
        # could deny the instructions here. So can a TOR rule whose lower bound is locked. Then, and
        # after any other trap, the handler goes to 2 because bit 0 of x4 is set.
        off = 0x181818 << n % 4 * 8 >> 8 & 0xFFFFFFFF
        rule = f"la x4, 2f\n  ori x4, x4, 1\n  li x30, {off:#x}\n  csrc pmpcfg1, x30"
        if mode == 1:
            rule += f"\n  la x30, 1f + {r.randrange(0, 32, 4)}\n  srli x30, x30, 2\n  " \
                f"csrw pmpaddr{n - 1}, x30"
        size = 4 if mode != 3 else r.choice([8, 16, 32])
        rule += f"\n  la x30, 1f + {r.randrange(0, 32 + (mode == 1), size)}\n" \
            "  srli x30, x30, 2\n" \
            f"  ori x30, x30, {size // 8 - 1 if mode == 3 else 0}\n" \
            f"  csrw pmpaddr{n}, x30\n  "
        if mode == 3:
            # The address is locked if the next rule is a locked TOR rule. The old one, as a NAPOT
            # address, could be for any part of the memory, with 2 and the trap handler.
            rule += f"csrr x31, pmpaddr{n}\n  bne x31, x30, 2f\n  "
        rule += self.set_config(n, self.config() | mode << 3)
        enter = f"{self.enter_user()}\n  " if r.randrange(2) else ""
        items = self.simples(8)
        items += [self.raw() for _ in range(r.randrange(2))]
        items += [
            f"beq {self.reg()}, {self.reg()}, 3f\n  {self.simple()}\n3:"
            for _ in range(r.randrange(3))
        ]
        r.shuffle(items)
        return Chunk(
            items, f"{rule}\n  {enter}.balign 32\n1:",
            "li x31, USER_DONE\n  ecall\n  .balign 32\n2:\n  li x4, 0")

    def zcmp_items(self, most: int) -> list[str]:
        """Pushes and pops, whose stack is in the data area, and double moves."""
        r = self.r
        if not self.rvc:
            return []
        lists = ["ra", "ra, s0", "ra, s0-s1"]
        lists += [f"ra, s0-s{n}" for n in [*range(2, 10), 11]]
        n = r.randrange(len(lists))
        count = n + 1 if n < 11 else 13
        size = (count * 4 + 15) // 16 * 16 + 16 * r.randrange(4)
        middle = f"DATA + {DATA_BYTES // 2}"
        # When some of the accesses fail, the others may have been done or not. So where rules may
        # deny an access, the stack and the registers get known values afterwards.
        mend = "\n  jal x1, mend" if self.pmp else ""
        # x2, x8 and x9 point to the data again afterwards.
        pointers = f"li x2, {middle}{mend}\n  mv x8, x2\n" \
            f"  li x9, SLOW + {SLOW_BYTES // 2}"
        items = []
        for _ in range(r.randrange(most) + 1):
            kind = r.randrange(5)
            one, two = r.sample(range(8), 2)
            if kind == 0:
                items.append(f"cm.mva01s s{one}, s{r.choice([one, two])}")
            elif kind == 1:
                items.append(f"cm.mvsa01 s{one}, s{two}\n  {pointers}")
            elif kind == 2:
                items.append(f"cm.push {{{lists[n]}}}, -{size}\n  {pointers}")
            elif kind == 3:
                items.append(f"addi x2, x2, -{size}\n"
                             f"  cm.pop {{{lists[n]}}}, {size}\n  {pointers}")
            else:
                items.append(
                    f"la x4, 2f\n  ori x4, x4, 1\n  jal x1, 1f\n  j 2f\n1:\n"
                    f"  cm.push {{{lists[n]}}}, -{size}\n  li x8, {middle}\n"
                    f"  li x{r.choice(self.pool)}, {value(r):#x}\n"
                    f"  {r.choice(['cm.popret', 'cm.popretz'])} {{{lists[n]}}}, {size}\n"
                    f"2:\n  li x4, 0\n  {pointers}")
        return items

    def zcmp(self) -> Chunk:
        items = self.zcmp_items(4) + self.simples(3)
        self.r.shuffle(items)
        return Chunk(items)

    def later(self) -> int:
        return irq_later(self.r, self.debug)

    def levels(self) -> int:
        """What the bench raises at once"""
        return self.r.randrange(16 if self.debug else 8)

    def wait(self) -> str:
        """WFI, with an interrupt or only a debug request sure to come. MIE is off, so that no
        interrupt is taken before."""
        r = self.r
        wake = self.later() | 1 << r.randrange(3)
        if self.debug and r.randrange(3) == 0:
            wake = wake & ~7 | 8
        return "csrci mstatus, 8\n  li x30, 0x888\n  csrs mie, x30\n" \
            f"  li x30, BENCH\n  li x31, {wake:#x}\n" \
            "  sw x31, 0x24(x30)\n  wfi" + r.choice(["", "\n  csrsi mstatus, 8"])

    def irq(self) -> Chunk:
        """Set interrupts at the bench, now or after some cycles, and turn them on and off."""
        r = self.r
        items = []
        for _ in range(r.randint(2, 5)):
            items.append(
                r.choice([
                    "csrsi mstatus, 8", "csrsi mstatus, 8", "csrci mstatus, 8",
                    f"li x30, {irq_enables(r):#x}\n"
                    f"  {r.choice(['csrw', 'csrs', 'csrc'])} mie, x30",
                    f"li x30, BENCH\n  li x31, {self.levels()}\n"
                    "  sw x31, 0x20(x30)",
                    f"li x30, BENCH\n  li x31, {self.later():#x}\n"
                    "  sw x31, 0x24(x30)",
                    self.wait()
                ]))
            items += self.simples(3)
        # Most often they stay on.
        return Chunk(items, after="csrsi mstatus, 8" if r.randrange(4) else "")

    KINDS = [(30, "straight"), (16, "forward"), (10, "loop"), (7, "call"),
             (8, "csr"), (3, "any_csr"), (9, "raws"), (4, "bad_access"),
             (2, "bad_jump"), (6, "user"), (3, "changed_code"), (2, "mprv"),
             (8, "zcmp")]
    PMP_KINDS = [(16, "pmp_data"), (16, "pmp_code"), (6, "mprv"), (6, "user")]

    IRQ_KINDS = [(12, "irq"), (12, "zcmp")]

    def first_rules(self) -> str:
        """The rules that all programs need: code, data, the bench's exit register."""

        def region(address: int, size: int) -> int:
            return address // 4 | (size // 8 - 1)

        mem, mml = self.core.mem, self.pmp == "mml"
        last = 0x1FFFFFFF if self.all_open else region(
            self.core.exit_addr & ~0xFFF, 0x1000)
        lines = [f"csrwi mseccfg, {self.start_mseccfg | 4 * mml}"]
        # NAPOT rules. In the first form all are legal without MML, and enough to go on when it
        # is set. In the second, code is for both modes, and so is the data.
        slow = 0x1F if self.all_open or self.seed % 2 else 0
        # Entry 15 still allows everything until its address is written, last.
        rules = [
            (12, region(self.core.slow, 0x10000), slow),
            (13, region(mem + DATA_START, 0x8000), 0x1F),
            (14, region(mem, 0x20000), 0x9D if mml else 0x1F),
            (15, last, 0x9B if mml else 0x1F),
        ]
        write = [
            f"li x30, {address:#x}\n  csrw pmpaddr{n}, x30"
            for n, address, _ in rules
        ]
        config = sum(config << n % 4 * 8 for n, _, config in rules)
        # The lower bounds of TOR rules for the two data areas
        for first, start in [(0, mem + DATA_START), (8, self.core.slow)]:
            lines.append(f"li x30, {start // 4:#x}")
            lines += [f"csrw pmpaddr{first + n}, x30" for n in range(4)]
        lines += [
            *write[:3], f"li x30, {config:#x}", "csrw pmpcfg3, x30", write[3]
        ]
        if mml:
            lines += [
                "csrwi mseccfg, 7",
                f"li x30, {0x9B9E1E00 | (0x1E if slow else 0):#x}",
                "csrw pmpcfg3, x30", f"csrwi mseccfg, {self.start_mseccfg | 1}"
            ]
        return "".join(f"  {x}\n" for x in lines)

    def straight(self) -> Chunk:
        return Chunk(
            self.simples(8) + (["fence"] if self.r.randrange(20) == 0 else []))

    def chunk(self, n: int) -> list[str]:
        """The lines of chunk n, by item, with the frame's as the first and the last."""
        self.r = random.Random(f"{self.seed} {n}")
        self.rvc = self.r.randrange(3) != 0
        self.trap_leaves = False
        kinds = self.KINDS + (self.PMP_KINDS if self.pmp else [])
        kinds = kinds + (self.IRQ_KINDS if self.interrupts else [])
        kind = self.r.choices([k for _, k in kinds], [w for w, _ in kinds])[0]
        made: Chunk = getattr(self, kind)()
        head, end = f"// {n}: {kind}", made.after
        if not self.rvc:
            head += "\n  .option push\n  .option norvc"
            end += "\n  .option pop" if end else ".option pop"
        return [
            f"{head}\n  {made.before}" if made.before else head, *made.items,
            end
        ]


HEAD = """// Cores: {core}
// Made by gen.py: seed {seed}, {chunks} chunks
#include "bench.S"
  .equ USER_DONE, 0x55
  .equ DATA, MEM + {data:#x}
  .equ SLOW, {slow_base:#x}
  .section .text
  .global _start
_start:
  la   x30, trap
  csrw mtvec, x30
  li   x30, 0x1800
  csrw mstatus, x30
  csrwi mscratch, 0
  csrwi mcause, 0
  csrwi mepc, 0
  csrwi mtval, 0
  li   x9, SLOW
  li   x30, SLOW + {slow}
  li   x31, {fill:#x}
1:
  sw   x31, 0(x9)
  slli x31, x31, 1
  xori x31, x31, 0x35
  addi x9, x9, 4
  bne  x9, x30, 1b
  li   x2, DATA + {middle}
  li   x8, DATA + {middle}
  li   x9, SLOW + {slow} / 2
  li   x1, 0
  li   x3, 0
  li   x4, 0
  li   x31, 0
  j    main
#include "boot.S"
main:
"""

# The handler goes on after the instruction that trapped, or in machine mode at x4 after a fetch
# error and whenever bit 0 of x4 is set. It shows the comparison all that the trap wrote. In user
# mode, ecall with x31 = USER_DONE ends it.
TAIL = """
finish:
  li   x30, BENCH
  sw   zero, 0x10(x30)
1:
  j    1b

// Sets the words below x2 and the registers that cm.push and cm.pop can use.
mend:
  .set n, -112
  .rept 28
  sw   zero, n(x2)
  .set n, n + 4
  .endr
  .irp n, 8, 9, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27
  li   x\\n, 0x01020304 * \\n
  .endr
  ret

  .balign 256
trap:
  csrr x30, mtval
  csrr x30, mstatus
  csrr x30, mcause
  addi x30, x30, -1
  beqz x30, 0f
  andi x30, x4, 1
  beqz x30, 1f
0:
  csrw mepc, x4
  li   x30, 0x1800
  csrs mstatus, x30
  li   x31, 0
  mret
1:
  csrr x30, mcause
  addi x30, x30, -8
  bnez x30, 2f
  addi x31, x31, -USER_DONE
  bnez x31, 2f
  li   x30, 0x1800
  csrs mstatus, x30
2:
  csrr x30, mepc
  lhu  x31, 0(x30)
  not  x31, x31
  andi x31, x31, 3
  addi x30, x30, 2
  bnez x31, 3f
  addi x30, x30, 2
3:
  csrw mepc, x30
  li   x31, 0
  mret
  .org {data:#x}
"""

# For programs with interrupts. mscratch has the address of IRQ_DATA, which is in the data's memory
# but out of reach of the random PMP rules:
#   +0 x31, +4 x29, +8 x30, +12 number of interrupts, +16 a table
IRQ_DATA = DATA_START + 0x4000
IRQ_TABLE = 256
IRQ_START = f"""  la   x30, trap + {{mode}}
  csrw mtvec, x30
  la   x30, _start + {IRQ_DATA:#x}
  csrw mscratch, x30
  li   x30, 0x888
  csrw mie, x30
  li   x30, BENCH
  li   x31, 0x641
  sw   x31, 0x24(x30)
  csrsi mstatus, 8
"""

# The handler shows the comparison what the interrupt wrote, and leaves all registers as they were.
# From the table it takes what the bench does next: the levels now, which are mostly 0, and those
# after some cycles.
IRQ_DIRECT = """trap:
  csrrw x30, mscratch, x30
  sw   x31, 0(x30)
  csrr x31, mcause
  bltz x31, irq_saved
  lw   x31, 0(x30)
  csrrw x30, mscratch, x30
  j    exception
"""
IRQ_VECTORED = """trap:
  .option push
  .option norvc
  j    exception
  .rept 31
  j    irq
  .endr
  .option pop
"""
IRQ_HANDLER = f"""
irq:
  csrrw x30, mscratch, x30
  sw   x31, 0(x30)
irq_saved:
  sw   x29, 4(x30)
  csrrw x31, mscratch, x30
  sw   x31, 8(x30)
  csrr x31, mcause
  csrr x31, mepc
  csrr x31, mtval
  csrr x31, mstatus
  lw   x31, 12(x30)
  addi x31, x31, 1
  sw   x31, 12(x30)
  andi x31, x31, {IRQ_TABLE - 1}
  sh3add x31, x31, x30
  li   x29, BENCH
  lw   x30, 16(x31)
  sw   x30, 0x20(x29)
  lw   x30, 20(x31)
  sw   x30, 0x24(x29)
  csrr x30, mscratch
  lw   x29, 4(x30)
  lw   x31, 0(x30)
  lw   x30, 8(x30)
  mret

exception:
"""
# The bench's checks after the program need it to stay in its loop.
IRQ_FINISH = """finish:
  csrci mstatus, 8
  li   x30, BENCH
  sw   zero, 0x24(x30)
  sw   zero, 0x20(x30)
"""

# For programs with debug requests. This one stops the debug code from asking for more.
DEBUG_STOP = IRQ_DATA + 16 + 8 * IRQ_TABLE
DEBUG_FINISH = f"""  la   x31, _start + {DEBUG_STOP:#x}
  sw   x31, 0(x31)
  sw   zero, 0x24(x30)
"""
# In the debug module's memory, where the core starts at 0x800 and after an exception goes on at
# 0x808. Like the interrupt handler it shows the comparison the CSRs, leaves all registers as they
# were, and takes from a table what the bench does next, and one of a few things to do.
DEBUG_TABLE = 64
DEBUG_ACTIONS = 8
DEBUG_CODE = f"""  .org {{page:#x}} + 0x400
debug_data:
  .word 0, 0, 0
  .org {{page:#x}} + 0x800
  .option push
  .option norvc
  j    debug
  nop
  j    debug_exception
  .option pop
debug:
  csrw dscratch0, x30
  csrw dscratch1, x31
  la   x30, debug_data
  sw   x29, 0(x30)
  csrr x31, dcsr
  csrr x31, dpc
  csrr x31, mstatus
  lw   x31, 4(x30)
  addi x31, x31, 1
  sw   x31, 4(x30)
  andi x31, x31, {DEBUG_TABLE - 1}
  sh1add x31, x31, x31
  la   x29, debug_table
  sh2add x31, x31, x29
  la   x30, _start + {DEBUG_STOP:#x}
  lw   x30, 0(x30)
  beqz x30, 1f
  la   x31, debug_nothing
1:
  li   x29, BENCH
  lw   x30, 0(x31)
  sw   x30, 0x20(x29)
  lw   x30, 4(x31)
  sw   x30, 0x24(x29)
  lw   x31, 8(x31)
  beqz x31, debug_load
  addi x31, x31, -1
  beqz x31, debug_ecall
  addi x31, x31, -1
  beqz x31, debug_illegal
  addi x31, x31, -1
  beqz x31, debug_dcsr
debug_end:
  la   x30, debug_data
  lw   x29, 0(x30)
  csrr x31, dscratch1
  csrr x30, dscratch0
  dret

  // Each of these three goes on at debug_exception. Nothing else may change.
debug_load:
  li   x30, 0x40000000
  lw   x30, 0(x30)
debug_ecall:
  ecall
debug_illegal:
  csrw mvendorid, x30
debug_exception:
  csrr x31, mcause
  csrr x31, mepc
  csrr x31, mtval
  csrr x31, mstatus
  csrr x31, dpc
  csrr x31, dcsr
  j    debug_end
debug_dcsr:
  csrr x31, dcsr
  csrw dcsr, x31
  csrr x31, dpc
  csrw dpc, x31
  j    debug_end

  .balign 4
debug_nothing:
  .word 0, 0, {DEBUG_ACTIONS}
debug_table:
"""

# For a core with debug_mprv: no MPRV in the debug code. x30 is debug_data.
DEBUG_MPRV_OFF = """  sw   x31, 8(x30)
  li   x29, 0x20000
  csrc mstatus, x29
  lw   x31, 4(x30)
"""
DEBUG_MPRV_BACK = """debug_end:
  la   x30, debug_data
  lw   x31, 8(x30)
  csrw mstatus, x31
"""


def program(core: Core,
            seed: int,
            chunks: int,
            keep: set[tuple[int, int]] | None = None,
            random_data: bool = True,
            interrupts: bool = False,
            debug: bool = False) -> str:
    """keep: which items, as (chunk, item), or None for all. debug: only with interrupts."""
    gen = Generator(seed, core, interrupts, debug)
    r = random.Random(f"{seed} data")
    out = [
        HEAD.format(seed=seed,
                    chunks=chunks,
                    slow=SLOW_BYTES,
                    slow_base=core.slow,
                    core=core.name,
                    middle=DATA_BYTES // 2,
                    fill=r.getrandbits(32),
                    data=DATA_START)
    ]
    out += [
        f"  li x{n}, {value(r):#x}\n" for n in sorted(POOL_LOW + POOL_HIGH)
    ]
    out.append(gen.first_rules())
    if interrupts:
        mode = random.Random(f"{seed} mtvec").choice(core.mtvec_modes)
        out.append(IRQ_START.format(mode=int(mode == "vectored")))
    for n in range(chunks):
        lines = gen.chunk(n)
        items = [
            x for i, x in enumerate(lines[1:-1])
            if keep is None or (n, i) in keep
        ]
        if items:
            out += [f"  {x}\n" for x in [lines[0], *items, lines[-1]] if x]
    tail = TAIL.format(data=DATA_START)
    if interrupts:
        handler = IRQ_VECTORED if mode == "vectored" else IRQ_DIRECT
        tail = tail.replace("trap:\n", handler + IRQ_HANDLER)
        tail = tail.replace("finish:\n", IRQ_FINISH)
    if debug:
        tail = tail.replace("  sw   zero, 0x24(x30)\n", DEBUG_FINISH)
    out.append(tail)
    if random_data:
        out += [
            f"  .word {r.getrandbits(32):#010x}\n"
            for _ in range(DATA_BYTES // 4)
        ]
    else:
        out.append(f"  .fill {DATA_BYTES // 4}, 4, 0x01020304\n")
    if interrupts:
        r = random.Random(f"{seed} interrupts")
        out.append(f"  .org {IRQ_DATA:#x}\n  .word 0, 0, 0, 0\n")
        out += [
            f"  .word {r.choice([0, 0, 0, 0, 0, r.randrange(8)])}, "
            f"{irq_later(r, debug):#x}\n" for _ in range(IRQ_TABLE)
        ]
    if debug:
        assert core.debug_memory is not None
        code = DEBUG_CODE.format(page=core.debug_memory - core.mem)
        if core.debug_mprv:
            code = code.replace("  lw   x31, 4(x30)\n", DEBUG_MPRV_OFF, 1)
            code = code.replace("debug_end:\n", DEBUG_MPRV_BACK)
        out.append(code)
        # Something always comes later: the program may have been about to wait for what this
        # replaces.
        out += [
            f"  .word {r.choice([0, 0, 0, 0, r.randrange(8)])}, "
            f"{irq_later(r, True) | 1 << r.randrange(3):#x}, "
            f"{r.randrange(DEBUG_ACTIONS)}\n" for _ in range(DEBUG_TABLE)
        ]
    return "".join(out)


def item_list(core: Core,
              seed: int,
              chunks: int,
              interrupts: bool = False,
              debug: bool = False) -> list[tuple[int, int]]:
    gen = Generator(seed, core, interrupts, debug)
    return [(n, i) for n in range(chunks)
            for i in range(len(gen.chunk(n)) - 2)]


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("core", choices=sorted(CORES))
    parser.add_argument("seed", type=int)
    parser.add_argument("--chunks", type=int, default=1000)
    parser.add_argument("--interrupts", action="store_true")
    parser.add_argument("--debug", action="store_true")
    args = parser.parse_args()
    sys.stdout.write(
        program(CORES[args.core],
                args.seed,
                args.chunks,
                interrupts=args.interrupts or args.debug,
                debug=args.debug))
    return 0


if __name__ == "__main__":
    sys.exit(main())
