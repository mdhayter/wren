#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Compare a core with Sail, the official model of RISC-V, instruction by instruction.

Random programs (gen.py), or with --tests the test programs of core_dv that Sail can run and those
in regressions/. Each program runs in the ways that cores.py lists: with memory stalls, and with the
cache on and off. compare.py compares the traces. The first random program that fails is made
shorter: the instructions that aren't needed for the failure are left out.

regressions/ has reference programs, not output: random programs that once found a bug, made shorter
and copied there by hand, to see that the bug doesn't come back. Each says in a comment what it
found. Its line "// Cores:" names the cores that it is for: others can be added if they have the
same memory map.

With --spike the other model is Spike, which ../spike/build.sh builds. Its memories and other
settings are read from Sail's.

With --interrupts there are also random interrupts, compared with Spike: the core's trace says when
it took one, and Spike has to take the same one there. With --debug there are debug requests too, on
the cores that run code in debug mode.

With --testrig the random programs are from TestRIG's generator (testrig.py) instead.

The same seeds always give the same programs. For new ones use --minutes, which starts from a seed
that it takes from the clock.

Needs the model that the core's unit test (rv_core_<core>/dv/run.sh) builds with the tracer, and in
the environment, unless they are on the PATH:
  RISCV       prefix of the unit test's compiler
  SAIL_RISCV  Sail's simulator, if not the one that build.sh puts in build/sail
  SPIKE_TRACE the program around Spike, if not the one that build.sh puts in build/spike
  QCVENGINE   TestRIG's generator, if not the one that build-testrig.sh puts in build/testrig
The programs are built with SAIL defined, which leaves out what Sail can't follow.
"""

import argparse
import collections
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import compare
import gen
import testrig
from cores import CORES, Core

HERE = Path(__file__).resolve().parent
REGRESSIONS = HERE / "regressions"
IP = HERE.parent.parent
SAIL_BUILT = IP.parent.parent / "build/sail/out/c_emulator/sail_riscv_sim"
SPIKE_BUILT = IP.parent.parent / "build/spike/spike_trace"
# The test programs switch on what they need besides this.
TEST_MARCH = "rv32im_zicsr_zifencei"
MARCH = "rv32imc_zicsr_zifencei_zba_zbb_zbc_zbs_zbkb_zbkx_zcb_zcmp"
SPIKE_ISA = f"{MARCH}_smepmp"
TIME_LIMIT = 60  # seconds, for one run of a model
TRACE_LIMIT = 200_000_000  # bytes, many times what a program needs
MOST_FAILURES = 10  # after which --minutes gives up


@dataclass
class Failure:
    what: str
    detail: str
    config: str


def dir_name(config: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", config).strip("-")


class Runner:

    def __init__(self, core: Core, unit: Path, build: Path, spike: bool,
                 interrupts: bool, debug: bool) -> None:
        self.core, self.build = core, build
        self.model_name = "Spike" if spike else "Sail"
        self.interrupts, self.debug = interrupts, debug
        self.model = (unit / f"obj0t/Vrv_core_{core.name}_tb").resolve()
        self.riscv = os.environ.get("RISCV", "riscv64-unknown-elf")
        self.sail = os.environ.get("SAIL_RISCV", str(SAIL_BUILT))
        self.sail_command = [
            self.sail, "--rv32", "--config-override",
            str(HERE / "common.json"), "--config-override",
            str(HERE / f"{core.name}.json")
        ]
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
        if spike:
            self.spike_command = self.spike_options()
        config = subprocess.run([self.sail, "--print-default-config"],
                                capture_output=True,
                                text=True).stdout
        for name in ("Smepmp", "Zcmp"):
            if f'"{name}"' not in config:
                sys.exit(f"{self.sail} doesn't have {name}: use build.sh")

    def spike_options(self) -> list[str]:
        """The command for spike_trace, except for the program and the limit."""
        program = os.environ.get("SPIKE_TRACE", str(SPIKE_BUILT))
        if not shutil.which(program):
            sys.exit(f"No {program}: set SPIKE_TRACE, or run spike/build.sh")

        def settings(name: str) -> Any:
            text = (HERE / f"{name}.json").read_text()
            return json.loads(re.sub(r"^\s*//.*$", "", text, flags=re.M))

        common, own = settings("common"), settings(self.core.name)
        misaligned = own["memory"].get("misaligned", {}).get("exceptions")
        granules = {
            region["attributes"]["misaligned_atomicity_granule_size_exp"]
            for region in own["memory"]["regions"]
        }
        if len(granules) != 1:
            sys.exit(f"{self.core.name}.json: Spike has one granule for all "
                     "memories")
        start = self.core.mem if self.core.boot_alias is None else self.core.boot_alias - 0x8000
        command = [
            program, f"--isa={SPIKE_ISA}{'' if misaligned else '_zicclsm'}",
            f"--pc={start + 0x8080:#x}",
            f"--hartid={common['platform']['hartid']}",
            f"--marchid={own['platform']['archid']}",
            f"--misaligned-granule={1 << granules.pop()}",
            f"--exit={self.core.exit_addr:#x}"
        ]
        for region in own["memory"]["regions"]:
            kind = "mem" if region["attributes"]["executable"] else "data"
            command.append(
                f"--{kind}={region['base']['value']}:{region['size']['value']}"
            )
        tval = own["base"].get("xtval_nonzero", {})
        if not tval.get("software_breakpoint", True):
            command.append("--ebreak-tval=0")
        if own["base"].get("writable_fiom", common["base"]["writable_fiom"]):
            command.append("--fiom=1")
        if self.debug:
            command.append(f"--debug-memory={self.core.debug_memory:#x}")
        return command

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

    def symbols(self, folder: Path, text: str) -> dict[str, int]:
        """Assemble a program and return its symbols."""
        self.assemble(folder, text, MARCH)
        names = subprocess.run([f"{self.riscv}-nm", "p.elf"],
                               cwd=folder,
                               check=True,
                               capture_output=True,
                               text=True).stdout
        return {
            x.split()[2]: int(x.split()[0], 16)
            for x in names.splitlines()
        }

    def run_core(self, folder: Path, config: str, seed: int) -> str | None:
        """Returns what the bench complains about."""
        run = folder / dir_name(config)
        run.mkdir()
        with open(run / "log", "w") as log:
            command = [
                "prlimit", f"--fsize={TRACE_LIMIT}",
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
            *self.sail_command, "--inst-limit",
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

    def run_spike(self, folder: Path, limit: int, log_name: str,
                  core_log: Path | None) -> None:
        """core_log: the core's trace, for a program with interrupts."""
        command = [
            *self.spike_command, f"--load={self.core.mem:#x}:p.bin",
            f"--limit={limit}"
        ]
        if self.core.boot_alias is not None:
            command.append(f"--load={self.core.boot_alias:#x}:alias.bin")
        if core_log:
            reader = compare.READERS[self.core.name]
            with open(core_log) as core:
                events = [
                    f"{count} {'debug' if step.debug else f'{step.pending:x}'}\n"
                    for count, step in compare.interrupts(
                        reader(core), self.core.exit_addr)
                ]
            events_file = core_log.with_name("interrupts")
            events_file.write_text("".join(events))
            command.append(f"--interrupts={events_file}")
        with open(folder / log_name, "w") as log:
            spike = subprocess.run(command,
                                   cwd=folder,
                                   stdout=log,
                                   stderr=subprocess.PIPE,
                                   text=True,
                                   timeout=TIME_LIMIT)
        if spike.returncode:
            raise RuntimeError(f"{folder}: Spike fails: {spike.stderr[:300]}")

    def check(self,
              folder: Path,
              text: str,
              seed: int,
              configs: list[str],
              counts: collections.Counter[str] | None = None,
              march: str = MARCH) -> Failure | None:
        """Run a program and return its first difference from the model."""
        self.assemble(folder, text, march)
        complaints = {c: self.run_core(folder, c, seed) for c in configs}
        name = f"trace_{self.core.name}_core.log"
        logs = {c: folder / dir_name(c) / name for c in configs}
        spike = self.model_name == "Spike"
        model_logs = {c: f"{self.model_name.lower()}.log" for c in configs}
        limit = 1000 + max(
            sum(1 for _ in open(x)) if x.exists() else 0
            for x in logs.values())
        if spike and not self.interrupts:
            self.run_spike(folder, limit, "spike.log", None)
        elif not spike:
            self.run_sail(folder, limit)
        read_model = compare.read_wren if spike else compare.read_sail
        for config in configs:
            try:
                if self.interrupts:
                    # Each run has its interrupts elsewhere.
                    model_logs[config] = f"spike-{dir_name(config)}.log"
                    self.run_spike(folder, limit, model_logs[config],
                                   logs[config])
                with open(logs[config]) as core, open(
                        folder / model_logs[config]) as model:
                    count = compare.compare(
                        compare.READERS[self.core.name](core),
                        read_model(model), self.core.exit_addr, 8,
                        self.model_name)
            except compare.Mismatch as found:
                return Failure(found.what, str(found), config)
            except (compare.TraceError, OSError) as error:
                return Failure("trace", str(error), config)
            if counts is not None:
                counts += count
            if complaints[config]:
                return Failure("the bench", str(complaints[config]), config)
        return None


class RandomSource:
    """The programs of gen.py. An item is a chunk's number and one of its instructions."""

    def __init__(self, runner: Runner, chunks: int) -> None:
        self.core, self.chunks = runner.core, chunks
        self.interrupts, self.debug = runner.interrupts, runner.debug

    def items(self, seed: int) -> list[tuple[int, int]]:
        return gen.item_list(self.core, seed, self.chunks, self.interrupts,
                             self.debug)

    def program(self,
                seed: int,
                keep: set[tuple[int, int]] | None = None,
                random_data: bool = True) -> str:
        return gen.program(self.core, seed, self.chunks, keep, random_data,
                           self.interrupts, self.debug)


class TestrigSource:
    """The programs of testrig.py. An item is an instruction of the generator's stream."""

    def __init__(self, runner: Runner, templates: list[str],
                 length: int) -> None:
        self.runner, self.templates, self.length = runner, templates, length

    def template(self, seed: int) -> str:
        return self.templates[seed % len(self.templates)]

    def stream(self, seed: int) -> list[int]:
        return testrig.stream(self.template(seed), seed, self.length)

    def items(self, seed: int) -> list[tuple[int, int]]:
        return [(n, 0) for n in range(len(self.stream(seed)))]

    def program(self,
                seed: int,
                keep: set[tuple[int, int]] | None = None,
                random_data: bool = True) -> str:
        words = [
            word for n, word in enumerate(self.stream(seed))
            if keep is None or (n, 0) in keep
        ]
        return testrig.program(self.runner.core, self.template(seed), seed,
                               words, self.runner.symbols,
                               self.runner.sail_command, self.runner.build)


def shorten(runner: Runner, source: RandomSource | TestrigSource, seed: int,
            failure: Failure, folder: Path) -> Path:
    """Leave out items, first many at a time, as long as the same kind of failure stays."""
    keep = source.items(seed)
    tries = 0

    def fails(some: list[tuple[int, int]]) -> bool:
        nonlocal tries
        tries += 1
        where = folder / f"t{tries}"
        found = runner.check(where, source.program(seed, set(some)), seed,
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
    # Seed 1 and plain data, as in regressions/, if it still fails with them
    for run_seed, random_data in ((1, False), (1, True), (seed, True)):
        last = folder / f"short-{run_seed}-{random_data}"
        text = source.program(seed, set(keep), random_data)
        found = runner.check(last, text, run_seed, [failure.config])
        if found and found.what == failure.what:
            break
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
                        help="the first program's (default 1)")
    parser.add_argument("--count",
                        type=int,
                        help="how many programs (default 32)")
    parser.add_argument("--minutes",
                        type=float,
                        help="start new programs for so long, instead")
    parser.add_argument("--chunks",
                        type=int,
                        default=1000,
                        help="how long a program is")
    parser.add_argument("--testrig",
                        metavar="TEMPLATE",
                        nargs="?",
                        const="each",
                        choices=["each", *testrig.TEMPLATES],
                        help="programs from TestRIG's generator (testrig.py): "
                        "one of its templates, or each in turn")
    parser.add_argument("--spike",
                        action="store_true",
                        help="compare with Spike instead of Sail")
    parser.add_argument("--interrupts",
                        action="store_true",
                        help="random programs with interrupts, with Spike")
    parser.add_argument("--debug",
                        action="store_true",
                        help="the same with debug requests too")
    parser.add_argument("--jobs",
                        type=int,
                        default=max(1, (os.cpu_count() or 2) // 2))
    parser.add_argument("--unit",
                        type=Path,
                        help="the unit test's build directory")
    parser.add_argument("--build", type=Path, help="where to work: replaced")
    parser.add_argument("--no-shorten", action="store_true")
    args = parser.parse_args()
    if args.minutes is not None and (args.count is not None or args.tests):
        parser.error("--minutes doesn't go with --count or --tests")
    if args.testrig and args.tests:
        parser.error("--testrig doesn't go with --tests")
    if args.minutes is not None and args.minutes <= 0:
        parser.error("--minutes is more than 0")
    interrupts = args.interrupts or args.debug
    if interrupts and (args.testrig or args.tests):
        parser.error("--interrupts and --debug don't go with --testrig or "
                     "--tests")
    if args.debug and not CORES[args.core].debug_code:
        parser.error(f"{args.core} doesn't run code in debug mode")
    count = 32 if args.count is None else args.count
    if count < 1 or args.chunks < 1 or args.jobs < 1:
        parser.error("--count, --chunks and --jobs start at 1")
    first = args.seed
    if first is None:
        # A later run doesn't repeat seeds, with fewer than 100 programs a second.
        first = 1 if args.minutes is None else 100 * int(time.time())

    top = IP.parent.parent / "build"
    unit = args.unit or top / f"rv-core-{args.core}-tb"
    build = (args.build or top / f"random-{args.core}").resolve()
    if build.exists():
        if not (build / "made-by-random-run").exists():
            sys.exit(f"{build} exists and isn't from an earlier run")
        shutil.rmtree(build)
    build.mkdir(parents=True)
    (build / "made-by-random-run").touch()
    runner = Runner(CORES[args.core], unit, build, args.spike or interrupts,
                    interrupts, args.debug)

    source: RandomSource | TestrigSource
    if args.testrig:
        names = list(testrig.TEMPLATES)
        source = TestrigSource(
            runner, names if args.testrig == "each" else [args.testrig],
            4 * args.chunks)
    else:
        source = RandomSource(runner, args.chunks)

    start = time.monotonic()
    counts: collections.Counter[str] = collections.Counter()
    failures: dict[int, Failure] = {}

    def test(source: Path) -> tuple[str, Failure | None]:
        march = MARCH if source.parent == REGRESSIONS else TEST_MARCH
        return source.stem, runner.check(build / source.stem,
                                         source.read_text(), 1,
                                         list(runner.core.runs), None, march)

    if args.tests:
        bad = 0
        sources = [HERE.parent / f"test_{n}.S" for n in runner.core.tests]
        for source in sorted(REGRESSIONS.glob("*.S")):
            cores = re.search(r"^// Cores: (.*)$", source.read_text(), re.M)
            if not cores or not set(cores[1].split()) <= set(CORES):
                sys.exit(f"{source}: no line '// Cores:', or an unknown core")
            if args.core in cores[1].split():
                sources.append(source)
        with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
            for name, failure in pool.map(test, sources):
                print(
                    f"FAIL  {name} {failure.config}: {failure.detail}" if
                    failure else f"PASS  {name}, {len(runner.core.runs)} runs")
                bad += failure is not None
        print("SOMETHING FAILED" if bad else "ALL PASS")
        return int(bad > 0)

    def one(seed: int) -> tuple[int, Failure | None, collections.Counter[str]]:
        mine: collections.Counter[str] = collections.Counter()
        folder = build / f"seed{seed}"
        failure = runner.check(folder, source.program(seed), seed,
                               list(runner.core.runs), mine)
        if not failure:
            shutil.rmtree(folder)
        return seed, failure, mine

    def more() -> bool:
        if args.minutes is None:
            return done < count
        return (time.monotonic() - start < 60 * args.minutes and
                len(failures) < MOST_FAILURES)

    done = 0  # or started
    running: set[concurrent.futures.Future[tuple[
        int, Failure | None, collections.Counter[str]]]] = set()
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        while running or more():
            while len(running) < args.jobs and more():
                running.add(pool.submit(one, first + done))
                done += 1
            ended, running = concurrent.futures.wait(
                running, return_when=concurrent.futures.FIRST_COMPLETED)
            for future in ended:
                seed, failure, mine = future.result()
                counts += mine
                if failure:
                    failures[seed] = failure
                    print(
                        f"FAIL  seed {seed} {failure.config}: {failure.what}",
                        flush=True)
    seconds = time.monotonic() - start
    total = ", ".join(f"{n} {name}" for name, n in counts.items())
    print(f"{done} programs from seed {first}, {len(runner.core.runs)} runs "
          f"each, {seconds:.0f} s: {total}")
    if not failures:
        print("ALL PASS")
        return 0
    seed, failure = min(failures.items(), key=lambda item: item[0])
    print(
        f"\n{len(failures)} programs fail. The first, seed {seed}:\n{failure.detail}"
    )
    if not args.no_shorten:
        shorten(runner, source, seed, failure, build / f"short{seed}")
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.CalledProcessError) as problem:
        sys.exit(f"ERROR: {problem}")
