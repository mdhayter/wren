#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Compare a core with Sail, the official model of RISC-V, instruction by instruction.

Random programs (gen.py), or with --tests the test programs of core_dv that Sail can run. Each
program runs in the ways that cores.py lists: with memory stalls, and with the cache on and off.
compare.py compares the traces. The first random program that fails is made shorter: the
instructions that aren't needed for the failure are left out.

Needs the model that the core's unit test (rv_core_<core>/dv/run.sh) builds with the tracer, and in
the environment, unless they are on the PATH:
  RISCV       prefix of the unit test's compiler
  SAIL_RISCV  Sail's simulator, if not the one that build.sh puts in build/sail
The programs are built with SAIL defined, which leaves out what Sail can't follow.
"""

import argparse
import collections
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

import compare
import gen
from cores import CORES, Core

HERE = Path(__file__).resolve().parent
IP = HERE.parent.parent
SAIL_BUILT = IP.parent.parent / "build/sail/out/c_emulator/sail_riscv_sim"
# The test programs switch on what they need besides this.
TEST_MARCH = "rv32im_zicsr_zifencei"
MARCH = "rv32imc_zicsr_zifencei_zba_zbb_zbc_zbs_zbkb_zbkx_zcb_zcmp"
TIME_LIMIT = 60  # seconds, for one run of a model


@dataclass
class Failure:
    what: str
    detail: str
    config: str


def dir_name(config: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", config).strip("-")


class Runner:

    def __init__(self, core: Core, unit: Path, build: Path) -> None:
        self.core, self.build = core, build
        self.model = (unit / f"obj0t/Vrv_core_{core.name}_tb").resolve()
        self.riscv = os.environ.get("RISCV", "riscv64-unknown-elf")
        self.sail = os.environ.get("SAIL_RISCV", str(SAIL_BUILT))
        if not self.model.exists():
            sys.exit(
                f"No {self.model}: run the unit test of rv_core_{core.name}")
        newer = [
            f for folder in core.sources for f in (IP / folder).rglob("*.*v")
            if f.stat().st_mtime > self.model.stat().st_mtime
        ]
        if newer:
            sys.exit(
                f"{newer[0]} is newer than the model: run the unit test of rv_core_{core.name}"
            )
        for tool, name in ((f"{self.riscv}-gcc", "RISCV"), (self.sail,
                                                            "SAIL_RISCV")):
            if not shutil.which(tool):
                sys.exit(f"No {tool}: set {name}" +
                         (", or run build.sh" if tool == self.sail else ""))
        config = subprocess.run([self.sail, "--print-default-config"],
                                capture_output=True,
                                text=True).stdout
        for name in ("Smepmp", "Zcmp"):
            if f'"{name}"' not in config:
                sys.exit(f"{self.sail} doesn't have {name}: use build.sh")

    def assemble(self, folder: Path, text: str, march: str) -> None:
        folder.mkdir(parents=True)
        (folder / "p.S").write_text(text)
        gcc = [
            f"{self.riscv}-gcc", f"-march={march}", "-mabi=ilp32", "-nostdlib",
            "-Wl,-N,--build-id=none,-e,boot,--no-warn-rwx-segments",
            "-Wa,-mno-relax", "-DBOOT_PAGE_ONLY", "-DSAIL",
            f"-I{IP}/rv_core_{self.core.name}/dv", f"-I{IP}/core_dv",
            f"-Ttext={self.core.mem:#x}", "-o", "p.elf", "p.S"
        ]
        subprocess.run(gcc, cwd=folder, check=True)
        copy = [f"{self.riscv}-objcopy", "-O", "binary", "-j", ".text"]
        subprocess.run([*copy, "p.elf", "p.bin"], cwd=folder, check=True)
        data = (folder / "p.bin").read_bytes()
        words = (data[i:i + 4].ljust(4, b"\0") for i in range(0, len(data), 4))
        (folder / "p.hex").write_text("".join(
            f"{int.from_bytes(w, 'little'):08x}\n" for w in words))
        if self.core.boot_alias is not None:
            # Sail has no memory at two addresses: a copy, which the program only starts in.
            (folder / "alias.bin").write_bytes(data[0x8000:0x10000])
            (folder / "alias.S"
             ).write_text('.section .alias, "ax"\n.incbin "alias.bin"\n')
            alias = [
                f"-Wl,--section-start=.alias={self.core.boot_alias:#x}",
                f"-Wl,--no-gc-sections,-e,{self.core.boot_alias + 0x80:#x}",
                "alias.S"
            ]
            subprocess.run([*gcc, *alias], cwd=folder, check=True)

    def run_core(self, folder: Path, config: str, seed: int) -> str | None:
        """Returns what the bench complains about."""
        run = folder / dir_name(config)
        run.mkdir()
        with open(run / "log", "w") as log:
            command = [
                str(self.model), "+prog=../p.hex", *self.core.runs[config],
                f"+verilator+seed+{seed % 2**31 + 1}"
            ]
            try:
                subprocess.run(command,
                               cwd=run,
                               stdout=log,
                               stderr=log,
                               timeout=TIME_LIMIT)
            except subprocess.TimeoutExpired:
                return "time limit"
        text = (run / "log").read_text()
        bad = re.search(r".*(ERROR|%Error).*", text)
        return bad[0] if bad else None if re.search("^PASS", text,
                                                    re.M) else "no PASS"

    def run_sail(self, folder: Path, limit: int) -> None:
        command = [
            self.sail, "--rv32", "--config-override",
            str(HERE / "common.json"), "--config-override",
            str(HERE / f"{self.core.name}.json"), "--inst-limit",
            str(limit), "--trace-instr", "--trace-gpr", "--trace-mem",
            "--trace-exception", "p.elf"
        ]
        with open(folder / "sail.log", "w") as log:
            sail = subprocess.Popen(command,
                                    cwd=folder,
                                    stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT)
            subprocess.run(["grep", "-v", r"^mem\[X"],
                           stdin=sail.stdout,
                           stdout=log,
                           check=True)  # fails if the disk is full
            try:
                sail.wait(TIME_LIMIT)
            except subprocess.TimeoutExpired:
                sail.kill()
                raise RuntimeError(f"{folder}: Sail doesn't end")
        if sail.returncode:
            with open(folder / "sail.log") as log:
                raise RuntimeError(f"Sail fails: {log.read(300)}")

    def check(self,
              folder: Path,
              text: str,
              seed: int,
              configs: list[str],
              counts: collections.Counter[str] | None = None,
              march: str = MARCH) -> Failure | None:
        """Run a program and return its first difference from Sail."""
        self.assemble(folder, text, march)
        complaints = {c: self.run_core(folder, c, seed) for c in configs}
        name = f"trace_{self.core.name}_core.log"
        logs = {c: folder / dir_name(c) / name for c in configs}
        self.run_sail(
            folder, 1000 + max(
                sum(1 for _ in open(x)) if x.exists() else 0
                for x in logs.values()))
        for config in configs:
            try:
                with open(logs[config]) as core, open(folder /
                                                      "sail.log") as sail:
                    count = compare.compare(
                        compare.READERS[self.core.name](core),
                        compare.read_sail(sail), self.core.exit_addr, 8)
            except compare.Mismatch as found:
                return Failure(found.what, str(found), config)
            except (compare.TraceError, OSError) as error:
                return Failure("trace", str(error), config)
            if counts is not None:
                counts += count
            if complaints[config]:
                return Failure("the bench", str(complaints[config]), config)
        return None


def shorten(runner: Runner, seed: int, chunks: int, failure: Failure,
            folder: Path) -> Path:
    """Leave out items, first many at a time, as long as the same kind of failure stays."""
    keep = gen.item_list(runner.core, seed, chunks)
    tries = 0

    def fails(some: list[tuple[int, int]]) -> bool:
        nonlocal tries
        tries += 1
        where = folder / f"t{tries}"
        found = runner.check(where,
                             gen.program(runner.core, seed, chunks, set(some)),
                             seed, [failure.config])
        same = found is not None and found.what == failure.what
        shutil.rmtree(where)
        return same

    size = len(keep) // 2
    while size:
        parts = [keep[i:i + size] for i in range(0, len(keep), size)]
        with concurrent.futures.ThreadPoolExecutor(8) as pool:
            # Each part alone left out; then together, if that still fails
            needless = [
                p for p, ok in zip(
                    parts,
                    pool.map(
                        lambda part: fails(
                            [x for x in keep if x not in set(part)]), parts))
                if ok
            ]
        gone = {x for p in needless for x in p}
        if gone and fails([x for x in keep if x not in gone]):
            keep = [x for x in keep if x not in gone]
        else:
            for part in needless:
                less = [x for x in keep if x not in set(part)]
                if fails(less):
                    keep = less
        size //= 2
    last = folder / "short"
    found = runner.check(last, gen.program(runner.core, seed, chunks,
                                           set(keep)), seed, [failure.config])
    print(f"Shortened to {len(keep)} items after {tries} tries: {last}/p.S")
    print(found.detail if found else "but the short program doesn't fail")
    return last


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("core", choices=sorted(CORES))
    parser.add_argument("--tests",
                        action="store_true",
                        help="the test programs instead of random ones")
    parser.add_argument("--seed",
                        type=int,
                        default=1,
                        help="the first program's")
    parser.add_argument("--count",
                        type=int,
                        default=32,
                        help="how many programs")
    parser.add_argument("--chunks",
                        type=int,
                        default=1000,
                        help="how long a program is")
    parser.add_argument("--jobs",
                        type=int,
                        default=max(1, (os.cpu_count() or 2) // 2))
    parser.add_argument("--unit",
                        type=Path,
                        help="the unit test's build directory")
    parser.add_argument("--build", type=Path, help="where to work: replaced")
    parser.add_argument("--no-shorten", action="store_true")
    args = parser.parse_args()
    if args.count < 1 or args.chunks < 1 or args.jobs < 1:
        parser.error("--count, --chunks and --jobs start at 1")

    top = IP.parent.parent / "build"
    unit = args.unit or top / f"rv-core-{args.core}-tb"
    build = (args.build or top / f"random-{args.core}").resolve()
    if build.exists():
        if not (build / "made-by-random-run").exists():
            sys.exit(f"{build} exists and isn't from an earlier run")
        shutil.rmtree(build)
    build.mkdir(parents=True)
    (build / "made-by-random-run").touch()
    runner = Runner(CORES[args.core], unit, build)

    start = time.monotonic()
    counts: collections.Counter[str] = collections.Counter()
    failures: dict[int, Failure] = {}

    def test(name: str) -> tuple[str, Failure | None]:
        text = (HERE.parent / f"test_{name}.S").read_text()
        return name, runner.check(build / name, text, 1,
                                  list(runner.core.runs), None, TEST_MARCH)

    if args.tests:
        bad = 0
        with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
            for name, failure in pool.map(test, runner.core.tests):
                print(
                    f"FAIL  {name} {failure.config}: {failure.detail}" if
                    failure else f"PASS  {name}, {len(runner.core.runs)} runs")
                bad += failure is not None
        print("SOMETHING FAILED" if bad else "ALL PASS")
        return int(bad > 0)

    def one(seed: int) -> tuple[int, Failure | None, collections.Counter[str]]:
        mine: collections.Counter[str] = collections.Counter()
        folder = build / f"seed{seed}"
        failure = runner.check(folder,
                               gen.program(runner.core, seed, args.chunks),
                               seed, list(runner.core.runs), mine)
        if not failure:
            shutil.rmtree(folder)
        return seed, failure, mine

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for seed, failure, mine in pool.map(
                one, range(args.seed, args.seed + args.count)):
            counts += mine
            if failure:
                failures[seed] = failure
                print(f"FAIL  seed {seed} {failure.config}: {failure.what}")
    seconds = time.monotonic() - start
    total = ", ".join(f"{n} {name}" for name, n in counts.items())
    print(f"{args.count} programs, {len(runner.core.runs)} runs each, "
          f"{seconds:.0f} s: {total}")
    if not failures:
        print("ALL PASS")
        return 0
    seed, failure = next(iter(failures.items()))
    print(
        f"\n{len(failures)} programs fail. The first, seed {seed}:\n{failure.detail}"
    )
    if not args.no_shorten:
        shorten(runner, seed, args.chunks, failure, build / f"short{seed}")
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.CalledProcessError) as problem:
        sys.exit(f"ERROR: {problem}")
