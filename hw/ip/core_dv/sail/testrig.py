# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Random programs from TestRIG's generator, QCVEngine, for run.py --testrig.

QCVEngine makes a stream of instructions, meant for a core that takes its next instruction from a
socket, whatever its PC is. Here the stream becomes a program in memory instead, so that nothing
changes in the cores: Sail takes the stream in that way (--rvfi-dii) and says where each instruction
is and what it does. Around it are a start and a trap handler of our own.

The programs only go forwards, so each of them ends. What changes in the stream:
- Jumps and branches that leave the program, or go back, get a short offset forwards. For jalr
  that means jal.
- The generator's data addresses become the program's data.
- Writes of CSRs that aren't in CSRS_WRITTEN become reads.
- Left out: loads from and stores to the program and the debug module's memory (Sail, which takes
  the stream, has neither in its memory), mret, wfi, cm.push and so on, and what gen.py and
  cores.py list for all cores and for this one.
"""

import os
import socket
import struct
import subprocess
import tempfile
import time
from collections.abc import Callable, Iterator
from pathlib import Path

import gen
from cores import Core

HERE = Path(__file__).resolve().parent
BUILT = HERE.parents[3] / "build/testrig/QCVEngine"
# QCVEngine's templates for what our cores have, and the instructions that they may use. The A
# extension is one that they don't have: every instruction of it is an illegal one.
TEMPLATES = {
    "random": "imc",
    "rv32ctxmix": "imac",
    "rv32mem": "imac",
    "all": "imc",
    "arith": "imc",
    "muldiv": "imc",
    "mem": "imc",
    "cache": "imc",
    "fencei": "imc",
    "control": "imc",
    "compressed": "imc",
    "csr": "imc",
    "unstructured": "imc",
}
DATA_START = gen.DATA_START
DATA_PAGES = 8
# mscratch, mepc, mtval, minstret, minstreth
CSRS_WRITTEN = (0x340, 0x341, 0x343, 0xB02, 0xB82)
# slli, srli, srai: some of cores.py's masks have them too, as gen.py makes them in another way
SHIFTS = (0x1013, 0x5013, 0x40005013)

# The trap handler has only x15, as TestRIG's own. It shows the comparison what the trap wrote.
FRAME = """// Cores: {core}
// Made by testrig.py: {what}
#include "bench.S"
  .section .text
  .global _start
_start:
  la   x30, trap
  lw   x31, 0(x30)  // the benches corrupt a load at the start, after the program's end
  csrw mtvec, x30
  li   x30, 0x1800
  csrw mstatus, x30
  csrwi mscratch, 0
  csrwi mcause, 0
  csrwi mepc, 0
  csrwi mtval, 0
  li   x30, 0x1fffffff  // all addresses, as boot.S, but without the two bits that Sail hasn't got
  csrw pmpaddr15, x30
  csrwi mseccfg, 2  // MMWP, always 1 in our cores
  .irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14  // Wren's reset values aren't 0
  csrw pmpaddr\\n, zero
  .endr
  .irp n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  li   x\\n, 0
  .endr
  j    main

  .balign 256
trap:
  csrr x15, mtval
  csrr x15, mstatus
  csrr x15, mcause
  csrr x15, mepc
trap_load:
  .option push
  .option norvc
  lhu  x15, 0(x15)
  .option pop
  not  x15, x15
  andi x15, x15, 3
  bnez x15, 1f
  csrr x15, mepc
  addi x15, x15, 4
  csrw mepc, x15
  mret
1:
  csrr x15, mepc
  addi x15, x15, 2
  csrw mepc, x15
  mret

finish:
  li   x30, BENCH
  sw   zero, 0x10(x30)
1:
  j    1b
#include "boot.S"
main:
{code}  .option norvc
  la   x30, finish
  jr   x30
  .org {data:#x}
  .set n, 1
  .rept {words}
  .set n, (n * 1103515245 + 12345) & 0xffffffff
  .word n
  .endr
"""


def frame(core: Core, what: str, code: str) -> str:
    return FRAME.format(core=core.name,
                        what=what,
                        code=code,
                        data=DATA_START,
                        words=DATA_PAGES * 0x400)


def stream(template: str, seed: int, length: int) -> list[int]:
    """The instructions of one QCVEngine program."""
    command = [
        os.environ.get("QCVENGINE", str(BUILT)), "-v", "0", "-r",
        f"rv32{TEMPLATES[template]}Zicsr_Zifencei", "--output-template",
        template, "--csr-exclude-regex", "^reserved$", "--output-seed",
        str(seed), "-L",
        str(length)
    ]
    result = subprocess.run(command,
                            check=True,
                            capture_output=True,
                            text=True)
    return [int(x, 16) for x in result.stdout.split()]


def bits(word: int, high: int, low: int) -> int:
    return word >> low & (1 << high - low + 1) - 1


def signed(value: int, width: int) -> int:
    return value - (1 << width) if value >> width - 1 & 1 else value


def size_of(word: int) -> int:
    return 4 if word & 3 == 3 else 2


# Where the bits of a jump's offset are in the instruction: (offset bit, instruction bit)
JAL = [(20, 31), *((i, i + 20) for i in range(1, 11)), (11, 20),
       *((i, i) for i in range(12, 20))]
BRANCH = [(12, 31), *((i, i + 20) for i in range(5, 11)),
          *((i, i + 7) for i in range(1, 5)), (11, 7)]
C_J = [(11, 12), (4, 11), (9, 10), (8, 9), (10, 8), (6, 7), (7, 6), (3, 5),
       (2, 4), (1, 3), (5, 2)]
C_B = [(8, 12), (4, 11), (3, 10), (7, 6), (6, 5), (2, 4), (1, 3), (5, 2)]


def offset_bits(word: int) -> list[tuple[int, int]] | None:
    """None: not a jump or branch with an offset."""
    if word & 0x7F == 0x6F:
        return JAL
    if word & 0x7F == 0x63 and bits(word, 14, 12) not in (2, 3):
        return BRANCH
    if word & 3 == 1 and bits(word, 15, 13) in (1, 5):
        return C_J
    if word & 3 == 1 and bits(word, 15, 13) in (6, 7):
        return C_B
    return None


def jump_register(word: int) -> tuple[int, int] | None:
    """The register and offset of jalr, c.jr or c.jalr."""
    if word & 0x707F == 0x67:
        return bits(word, 19, 15), signed(word >> 20, 12)
    if word & 0xE07F == 0x8002 and bits(word, 11, 7):
        return bits(word, 11, 7), 0
    return None


def data_address(word: int, x: list[int]) -> int | None:
    """Where a load or store goes; None: neither."""
    if word & 0x7F == 0x03:
        base, offset = bits(word, 19, 15), signed(word >> 20, 12)
    elif word & 0x7F == 0x23:
        base, offset = bits(word, 19, 15), signed(
            bits(word, 31, 25) << 5 | bits(word, 11, 7), 12)
    elif word & 0xE003 in (0x4000, 0xC000):  # c.lw, c.sw
        base = 8 + bits(word, 9, 7)
        offset = bits(word, 12, 10) << 3 | bits(word, 6, 6) << 2 | bits(
            word, 5, 5) << 6
    elif word & 0xF003 == 0x8000:  # c.lbu, c.lh, c.lhu, c.sb, c.sh: up to 3 more
        base, offset = 8 + bits(word, 9, 7), 0
    elif word & 0xE003 == 0x4002:  # c.lwsp
        base, offset = 2, bits(word, 12, 12) << 5 | bits(
            word, 6, 4) << 2 | bits(word, 3, 2) << 6
    elif word & 0xE003 == 0xC002:  # c.swsp
        base, offset = 2, bits(word, 12, 9) << 2 | bits(word, 8, 7) << 6
    else:
        return None
    return x[base] + offset & 0xFFFFFFFF


class Dii:
    """Sail with its RVFI-DII socket."""

    def __init__(self, command: list[str]) -> None:
        for _ in range(5):  # somebody else may take the port
            with socket.socket() as free:
                free.bind(("127.0.0.1", 0))
                port = free.getsockname()[1]
            self.sail = subprocess.Popen(
                [*command, "--rvfi-dii", str(port)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL)
            for _ in range(200):
                try:
                    self.socket = socket.create_connection(("127.0.0.1", port),
                                                           10)
                    self.socket.setsockopt(socket.IPPROTO_TCP,
                                           socket.TCP_NODELAY, 1)
                    return
                except ConnectionRefusedError:
                    if self.sail.poll() is not None:
                        break
                    time.sleep(0.02)
            self.close()
        raise RuntimeError("no connection to Sail's --rvfi-dii")

    def close(self) -> None:
        if hasattr(self, "socket"):
            self.socket.close()
        self.sail.kill()
        self.sail.wait()

    def step(self, word: int) -> tuple[int, int, int, int]:
        """Returns the PC, the next PC, the register written and its value."""
        self.socket.sendall(struct.pack("<IHBx", word, 0, 1))
        packet = b""
        while len(packet) < 88:
            part = self.socket.recv(88 - len(packet))
            if not part:
                raise RuntimeError("Sail ended")
            packet += part
        _, pc, next_pc, _, _, _, data = struct.unpack("<7Q", packet[:56])
        rd = packet[84]
        return pc, next_pc, rd, data & 0xFFFFFFFF


class Converter:

    def __init__(self, core: Core, words: list[int]) -> None:
        self.core, self.words = core, words
        self.data = core.mem + DATA_START
        # Where no load or store may go: the program, also at its other address, and debug memory
        self.no_data = [(core.mem, self.data)]
        if core.boot_alias is not None:
            self.no_data.append((core.boot_alias, core.boot_alias + 0x8000))
        if core.debug_memory is not None:
            self.no_data.append(
                (core.debug_memory, core.debug_memory + 0x1000))
        self.x = [0] * 32
        self.csrs_left_out = {**gen.CSRS_LEFT_OUT, **core.csrs_left_out}

    def data_page(self, word: int) -> int:
        """Moves the generator's data addresses, which it makes with lui."""
        if word & 0x7F != 0x37:
            return word
        page = word >> 12
        if 0x08000 <= page < 0x08400 or page == 0x80008:
            page = (self.data >> 12) + page % DATA_PAGES
        elif 0x40000 <= page < 0x40600:  # it shifts these left by 1
            page = (self.data >> 13) + (page >> 8) % (DATA_PAGES // 2)
        return page << 12 | word & 0xFFF

    def fitted(self, word: int, pc: int, end: int) -> int | None:
        """The instruction as it can be at pc, or None."""
        size = size_of(word)
        word = self.data_page(word if size == 4 else word & 0xFFFF)
        if word & 0xFE00707F not in SHIFTS and any(
                word & mask == match
                for mask, match, _ in self.core.insns_left_out):
            return None
        if word in (0x10500073, 0x30200073,
                    0x7B200073) or (word & 0xE003
                                    == 0xA002):  # wfi, mret, dret, Zcmp
            return None
        if word & 0x7F == 0x73 and bits(word, 13, 12):
            csr = word >> 20
            if csr in self.csrs_left_out:
                return None
            if csr not in CSRS_WRITTEN:
                word = csr << 20 | 2 << 12 | word & 0xF80 | 0x73  # csrr
        address = data_address(word, self.x)
        if address is not None and any(start - 4 < address < end
                                       for start, end in self.no_data):
            return None
        jump = jump_register(word)
        if jump:
            target = self.x[jump[0]] + jump[1] & 0xFFFFFFFE
            if pc + size <= target <= min(pc + 256, end):
                return word
            offset = target & 0x7FE
            if size == 4:
                word = word & 0xF80 | 0x6F  # jal
            else:
                word = 0x2001 if word & 0x1000 else 0xA001  # c.jal, c.j
        places = offset_bits(word)
        if places:
            if not jump:
                offset = signed(sum(bits(word, i, i) << o for o, i in places),
                                max(places)[0] + 1)
            if jump or not size <= offset <= 256 or pc + offset > end:
                offset = size + (offset >> 1 & 7) * 2
                for o, i in places:
                    word = word & ~(1 << i) | bits(offset, o, o) << i
        return word

    def run(self, sail: Dii, symbols: dict[str, int],
            image: bytes) -> tuple[dict[int, int], int]:
        """Returns the instructions with their addresses, and the address after the last one run."""
        code: dict[int, int] = {}
        main, end = symbols["main"], self.data - 0x200
        left: Iterator[int] = iter(self.words)
        # lui and jalr to the start, wherever Sail begins
        boot = symbols["boot"]
        sail.step(boot + 0x800 >> 12 << 12 | 0x2B7)
        pc = sail.step((boot & 0xFFF) << 20 | 0x28067)[1]
        while True:
            if pc < main:  # the frame
                at = pc - self.core.mem
                word = int.from_bytes(image[at:at + 4], "little")
                if pc == symbols["trap_load"]:
                    # Sail's memory hasn't got the program, only its last two bits count
                    word = (code[self.x[15]] & 3) << 20 | 0x793
            else:
                fitted = None
                while fitted is None:
                    raw = next(left, None)
                    if raw is None or pc > end - 256:
                        return code, pc
                    fitted = self.fitted(raw, pc, end)
                code[pc] = word = fitted
            size = size_of(word)
            at, pc, rd, data = sail.step(word if size == 4 else word & 0xFFFF)
            if rd:
                self.x[rd] = data


def program(core: Core, template: str, seed: int, words: list[int],
            build: Callable[[Path, str], dict[str, int]], sail: list[str],
            work: Path) -> str:
    """The program in assembly.

    build assembles a program in a folder as p.elf and p.bin, and returns its symbols; sail is the
    command that runs p.elf.
    """
    what = f"{template}, seed {seed}"
    with tempfile.TemporaryDirectory(dir=work) as name:
        folder = Path(name) / "frame"
        symbols = build(folder, frame(core, what, ""))
        dii = Dii([*sail, str(folder / "p.elf")])
        try:
            code, end = Converter(core,
                                  words).run(dii, symbols,
                                             (folder / "p.bin").read_bytes())
        finally:
            dii.close()
    lines, pc = [], symbols["main"]
    for address, word in sorted(code.items()):
        if address > pc:
            lines.append(f"  .space {address - pc}\n")
        lines.append(f"  .half {word:#06x}\n" if size_of(word) == 2 else
                     f"  .half {word & 0xFFFF:#06x}, {word >> 16:#06x}\n")
        pc = address + size_of(word)
    if end > pc:
        lines.append(f"  .space {end - pc}\n")
    return frame(core, what, "".join(lines))
