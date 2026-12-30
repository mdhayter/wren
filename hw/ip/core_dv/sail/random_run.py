#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Run random programs (gen.py) on a core and on Sail, and compare every instruction (compare.py).

Each program runs with the core's cache off and on, without and with memory stalls. The first
failure is made shorter: the instructions that aren't needed for it are left out.

Needs the same as run.sh, which runs fixed programs: the core's model with the tracer, and RISCV
and SAIL_RISCV in the environment, or both tools on the PATH.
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

HERE = Path(__file__).resolve().parent
IP = HERE.parent.parent
MARCH = "rv32imc_zicsr_zifencei_zba_zbb_zbc_zbs_zbkb_zbkx_zcb"
CONFIGS = [(cache, stall) for cache in (0, 1) for stall in (0, 40)]
SOURCES = {"kudu": ["rv_core_kudu", "kudu_icache", "../vendor/microsoft_kudu"]}
TIME_LIMIT = 60  # seconds, for one run of a model


@dataclass
class Failure:
    what: str
    detail: str
    config: tuple[int, int]


class Runner:

    def __init__(self, core: str, unit: Path, build: Path) -> None:
        self.core, self.build = core, build
        self.model = (unit / f"obj0t/Vrv_core_{core}_tb").resolve()
        self.riscv = os.environ.get("RISCV", "riscv64-unknown-elf")
        self.sail = os.environ.get("SAIL_RISCV", "sail_riscv_sim")
        if not self.model.exists():
            sys.exit(f"No {self.model}: run the unit test of rv_core_{core}")
        newer = [
            f for folder in SOURCES[core] for f in (IP / folder).rglob("*.sv")
            if f.stat().st_mtime > self.model.stat().st_mtime
        ]
        if newer:
            sys.exit(
                f"{newer[0]} is newer than the model: run the unit test of rv_core_{core}"
            )
        for tool, name in ((f"{self.riscv}-gcc", "RISCV"), (self.sail,
                                                            "SAIL_RISCV")):
            if not shutil.which(tool):
                sys.exit(f"No {tool}: set {name}")

    def assemble(self, folder: Path, text: str) -> None:
        folder.mkdir(parents=True)
        (folder / "p.S").write_text(text)
        gcc = [
            f"{self.riscv}-gcc", f"-march={MARCH}", "-mabi=ilp32", "-nostdlib",
            "-Wl,-N,--build-id=none,-e,boot,--no-warn-rwx-segments",
            "-Wa,-mno-relax", "-DBOOT_PAGE_ONLY", "-DSAIL",
            f"-I{IP}/rv_core_{self.core}/dv", f"-I{IP}/core_dv",
            "-Ttext=0x80000000", "-o", "p.elf", "p.S"
        ]
        subprocess.run(gcc, cwd=folder, check=True)
        copy = [f"{self.riscv}-objcopy", "-O", "binary", "-j", ".text"]
        subprocess.run([*copy, "p.elf", "p.bin"], cwd=folder, check=True)
        data = (folder / "p.bin").read_bytes()
        words = (data[i:i + 4].ljust(4, b"\0") for i in range(0, len(data), 4))
        (folder / "p.hex").write_text("".join(
            f"{int.from_bytes(w, 'little'):08x}\n" for w in words))

    def run_core(self, folder: Path, config: tuple[int, int],
                 seed: int) -> str | None:
        """Returns what the bench complains about."""
        run = folder / f"c{config[0]}-s{config[1]}"
        run.mkdir()
        with open(run / "log", "w") as log:
            command = [
                str(self.model), "+prog=../p.hex", f"+icache={config[0]}",
                f"+stall={config[1]}", f"+verilator+seed+{seed % 2**31 + 1}"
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
            str(HERE / f"{self.core}.json"), "--inst-limit",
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
                           stdout=log)
            try:
                sail.wait(TIME_LIMIT)
            except subprocess.TimeoutExpired:
                sail.kill()
                raise RuntimeError(f"{folder}: Sail doesn't end")
        if sail.returncode:
            with open(folder / "sail.log") as log:
                raise RuntimeError(f"Sail fails: {log.read(300)}")

    def check(
            self,
            folder: Path,
            text: str,
            seed: int,
            configs: list[tuple[int, int]],
            counts: collections.Counter[str] | None = None) -> Failure | None:
        """Run a program and return its first difference from Sail."""
        self.assemble(folder, text)
        complaints = {c: self.run_core(folder, c, seed) for c in configs}
        logs = {
            c: folder / f"c{c[0]}-s{c[1]}" / f"trace_{self.core}_core.log"
            for c in configs
        }
        self.run_sail(
            folder, 1000 + max(
                sum(1 for _ in open(x)) if x.exists() else 0
                for x in logs.values()))
        for config in configs:
            try:
                with open(logs[config]) as core, open(folder /
                                                      "sail.log") as sail:
                    count = compare.compare(compare.READERS[self.core](core),
                                            compare.read_sail(sail),
                                            compare.EXIT_ADDR, 8)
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
    keep = gen.item_list(seed, chunks)
    tries = 0

    def fails(some: list[tuple[int, int]]) -> bool:
        nonlocal tries
        tries += 1
        where = folder / f"t{tries}"
        found = runner.check(where, gen.program(seed, chunks, set(some)), seed,
                             [failure.config])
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
    found = runner.check(last, gen.program(seed, chunks, set(keep)), seed,
                         [failure.config])
    print(f"Shortened to {len(keep)} items after {tries} tries: {last}/p.S")
    print(found.detail if found else "but the short program doesn't fail")
    return last


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("core", choices=sorted(SOURCES))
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
    runner = Runner(args.core, unit, build)

    start = time.monotonic()
    counts: collections.Counter[str] = collections.Counter()
    failures: dict[int, Failure] = {}

    def one(seed: int) -> tuple[int, Failure | None, collections.Counter[str]]:
        mine: collections.Counter[str] = collections.Counter()
        folder = build / f"seed{seed}"
        failure = runner.check(folder, gen.program(seed, args.chunks), seed,
                               CONFIGS, mine)
        if not failure:
            shutil.rmtree(folder)
        return seed, failure, mine

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for seed, failure, mine in pool.map(
                one, range(args.seed, args.seed + args.count)):
            counts += mine
            if failure:
                failures[seed] = failure
                print(
                    f"FAIL  seed {seed} cache={failure.config[0]} stall={failure.config[1]}%: "
                    f"{failure.what}")
    print(
        f"{args.count} programs, {len(CONFIGS)} runs each, {time.monotonic() - start:.0f} s: "
        + ", ".join(f"{n} {name}" for name, n in counts.items()))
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
