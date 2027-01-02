# rv_core_kudu

Microsoft's CHERIoT-Kudu core as an RV32IMC core (CHERIoT off), with `kudu_icache`, on TL-UL.
It takes the place of `rv_core_ibex` in a top; it is a block of its own, with its own registers.

```sh
dv/run.sh      # lint and unit tests; about a minute
```

## Design
- **Fetch:** Kudu's 64-bit port, then `kudu_icache`, then a 32-bit TL-UL host.
  FENCE.I empties the cache.
  The debug module's memory is never cached.
- **Data:** a 32-bit TL-UL host, one access at a time.
- **PMP:** as in `rv_core_ibex`, with the same parameters (`PMPEnable`, `PMPGranularity`, `PMPNumRegions` and the reset values).
  Kudu has the registers, and `kudu_pmp` checks both halves of each fetch and each data access.
  It has the rules of Ibex's `ibex_pmp`, but compares the address of a fetch only once for both halves.
  A forbidden access doesn't reach the bus.
  When a program changes the PMP, the core fetches again what follows.
  In debug mode the locked entries still count, except in the debug module's memory, as on Ibex.
  A misaligned access has two parts, and the allowed one is made even if the other is forbidden, as on Ibex.
- **Start:** no fetch leaves the block until pwrmgr enables the core.
  After an integrity error or a double fault the core never fetches again until reset.
- **Integrity:** the control bits of every response are checked, but not the data.
  This matches `rv_core_ibex` without lockstep.
  The core reads ahead, so it can read memory that was never written.
  The check bits there aren't valid, and checking them would raise a fatal alert for data that the program never uses.
  So corrupted data isn't noticed.
- **`PipeLine`** adds FIFOs on both buses, for timing.
  Wren leaves it off: its main crossbar has a register on the core's requests instead.
- **The debug request** goes through a register, for timing.
- **Sleep:** pwrmgr sees the core asleep while it waits in WFI with nothing to wake it.
  The block also waits until no fetch is in flight, as Ibex does, so that stopping the clocks doesn't cut an access in half.
- **Crash dump:** rstmgr gets what `rv_core_ibex` gives it, so software can see after a reset where the core was.
  The current PC is the first instruction that Kudu hasn't issued, and the next PC the one that it predicts after it.
  After a double fault the PC and address of the earlier exception are kept too.
  If an interrupt was taken in between, they are the interrupt's, as in Ibex.
  With the parameter `CrashDump` off, rstmgr gets zeros.
- **Double fault:** an exception before the MRET of an earlier one stops the core until a reset, as in `rv_core_ibex`, and sends the fatal hardware alert.
  So the crash dump keeps the first two exceptions when a trap handler itself fails again and again.
  With the parameter `HaltDoubleFault` off, the core goes on, and each further exception before an MRET moves the crash dump on by one.
- The types of the signals to pwrmgr and rstmgr come from `rv_core_ibex_pkg`, because Pavona's templates use them.
- **Early loads are off.**
  Kudu can start a load a cycle earlier in address ranges that have no read side effects.
  Its built-in range is 0x80xx_xxxx, which the Wren tops don't use.

[Notes](doc/notes.md): what differs from Ibex, for the hardware around it and for software.

## Registers
`data/rv_core_kudu.hjson` describes them.
`ICACHE_CTRL.ENABLE` is 0 out of reset.
The simulation window is at offset 0x80.

## Instruction trace
In simulations that define `RVFI` (Wren's Verilator model does), Kudu's own tracer writes `trace_kudu_core.log` in the working directory: time, cycle, PC, instruction, registers and memory address.
`-->` marks an instruction that trapped, `==>` an interrupt.
Our bench adds a line `N <pending> <cause> <address>` for each interrupt: `mip` when the core chose it, and the address to return to.
The core file is `microsoft:ip:kudu_tracer`; a test bench depends on it, the design does not.

## Tests
`dv/rv_core_kudu_tb.sv`: two memories (1 and 5 cycles), the block's registers and the bench as a second host on them.
The programs run with the pipeline and the cache off and on, without and with 40% random stalls.
One model is without `CrashDump`, and one without `HaltDoubleFault`.
- `dv/test_block.S`: hart ID, `FPGA_INFO`, 60 interrupts of the three kinds, 64 among writes of PMP registers, 40 that go away again after 1 to 40 cycles, WFI, sleep with the wake-up 1 to 200 cycles later, bus errors on load, store and fetch, 11 debug requests, one of them out of sleep (through a jump with nothing after it, as in `rv_dm`), 40 that go away again after 1 to 40 cycles, one with `mstatus.MPRV` set, code in both memories with the cache switched on and off, alerts, exceptions in debug mode, the PMP in debug mode and with misaligned accesses, the crash dump (asleep, in a loop, stuck in a load, after one exception and after a double fault).
- `dv/test_halt.S`: four double faults, one of them in an interrupt taken in the handler, and an integrity error: the core stops, nothing starts it again, and the crash dump stays.
- `../core_dv/test_pmp.S`, as for `rv_core_vexii`: the PMP on fetches.
  Code with instructions of 2 and 4 bytes, also across boundaries, from each start into regions at each word, of each kind.
  Jumps away from a forbidden half, predicted or not, and locked entries in machine mode.
  A change of the rules counts from the next instruction on, and user mode can't make one.
- `../core_dv/test_smepmp.S`, as for `rv_core_vexii`: the PMP after a reset, and Smepmp.
  All 16 kinds of rule, with and without `mseccfg.MML`: a load, a store and a jump in each mode, and with `mstatus.MPRV`.
  What stays locked, and the bits of `mseccfg` that can't be cleared or set again.
- `../core_dv/test_zcb.S`, as for `rv_core_vexii`: each Zcb instruction with all registers and offsets, against the 32-bit instruction that it stands for, and the reserved encodings.
- `../core_dv/test_zbk.S`, as for `rv_core_vexii`: Zbkb and Zbkx against the same worked out with shifts and logic, and the reserved encodings.
- `../core_dv/test_minstret.S`, as for `rv_core_vexii`: the exact count of instructions, with branches, exceptions, failing loads and stores, and interrupts.
- `../core_dv/test_zcmp.S`, as for `rv_core_vexii`: Zcmp against a model in software, with every register list, stack size and pair of registers, then with interrupts and access faults in the middle, and the reserved encodings.
  `minstret` counts each as one instruction.
- `dv/test_zcmp_debug.S`: single steps, with `minstret`, and debug requests among the Zcmp instructions of `../core_dv/zcmp_seq.S`.
  Its debug code needs a core that runs code in debug mode.
- `../kudu_icache/dv/test_icache.S`: rewritten code, the uncached region, fetch errors.
- `../core_dv/sail/run.py kudu`, after the unit test: random programs, 32 by default, on the core and on Sail, the official model of RISC-V, compared instruction by instruction.
  All instructions of the core, in machine and user mode, with illegal ones, failing loads, stores and fetches, CSRs, changed code, and PMP rules with and without Smepmp.
  It makes the first program that fails shorter, down to the instructions that matter.
  `gen.py` and `cores.py` list what the programs leave out, and why.
  With `--minutes` it goes on with new programs for so long.
  With `--tests` it runs six of the programs above instead, and those in `../core_dv/sail/regressions/`: random programs that once found a bug, made shorter and kept, to see that it doesn't come back.
  With `--testrig` the random programs are from the generator of [TestRIG](https://github.com/CTSRD-CHERI/TestRIG), which others have used on many cores.
  `../core_dv/sail/testrig.py` makes its streams of instructions into programs in memory, so nothing changes in the core; its first comment lists what else changes.
  It has no templates for Zba, Zbb, Zbc, Zbs, Zbkb, Zbkx, Zcb, Zcmp and PMP rules: only our own programs really test those.
  `../core_dv/sail/build-testrig.sh` builds the generator.
  The comparison needs [Sail's simulator](https://github.com/riscv/sail-riscv) with Smepmp and Zcmp, which no release has yet: `../core_dv/sail/build.sh` builds it in about ten minutes, with patches from two open pull requests there.
  Left out are interrupts, which Sail can't take at the same moment as the core: see `--interrupts` below.
  With `--spike` the other model is [Spike](https://github.com/riscv-software-src/riscv-isa-sim), inside a small program of ours, `../core_dv/spike/spike_trace.cc`, which `../core_dv/spike/build.sh` builds.
- `../core_dv/sail/run.py kudu --interrupts`: random programs with random interrupts, on the core and on Spike.
  The core's trace says when it took an interrupt and what was pending.
  Spike then has to take the same one, and all instructions after it have to agree, with `mepc`, `mcause`, `mtval` and `mstatus`, which the handler reads.
  The part of a Zcmp instruction that ran before an interrupt may only have done what the whole one does again.
  The bench checks that an enabled interrupt is taken within three instructions.
  Not checked: what `mip` reads.
- `../core_dv/sail/run.py kudu --debug`: the same with random debug requests too.
  The debug code reads `dpc`, `dcsr` and `mstatus`, has exceptions, and goes back with `dret`.
  The bench checks that a request is taken within three instructions, and before an interrupt.
- `../core_dv/check.sh` runs the unit test and all comparisons but those with interrupts and debug requests, for all three cores or for those named: `check.sh kudu`.
  `--minutes 60` takes new random programs for an hour for each core and generator.
- `dv/kudu_pmp_tb.sv`: `kudu_pmp` gives the same answers as Pavona's copy of `ibex_pmp`, for a million random sets of rules and accesses with each granularity of 4, 8 and 16 bytes.
- Pavona's assertions are on, in the block and in the bus blocks around it (`util/verilator-assert`).
- The bench checks: no fetch before the enable, waiting requests don't change, and a loop in the cache doesn't read the bus.
  The core is never reported asleep with an access on a bus, before another one that nothing woke it for, or with a wake-up that has been there for more than a few cycles.
  After a corrupted fetch response, data response or register access it checks the alert, `ERR_STATUS` and that fetching stops.
- `dv/check_trace.py` follows the first three programs through each trace: addresses, instruction words (the program's, or stored by it earlier), register values, traps, interrupts and debug entries.
- `sw/device/lib/dif/dif_rv_core_kudu_unittest.cc` tests the DIF on a register model, on the host.
- Not tested: a debugger, other bus hosts writing to code or data, the timer interrupt's synchroniser (everything here has one clock), the range of return prediction (it only changes the speed).
