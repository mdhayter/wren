# rv_core_vexii

The [VexiiRiscv](https://github.com/SpinalHDL/VexiiRiscv) core on TL-UL.
It takes the place of `rv_core_ibex` in a top; it is a block of its own, with its own registers.

```sh
dv/run.sh      # lint and unit tests; about 1 minute
```

## The core
- 32-bit, in order, two instructions at a time.
- RV32IMC with Zcb, Zcmp, Zba, Zbb, Zbc, Zbs, Zbkb and Zbkx, machine and user modes.
- PMP with 16 entries, 4 bytes and up, and Smepmp.
  After a reset it allows only the ROM's first 2 KiB and the peripherals, as Ibex's in Wren (`ibex_pmp_reset_pkg.sv`): software opens the rest first.
  The core fetches 8 bytes at a time, and checks each half (our patch): code up to a boundary runs, and the first instruction that needs a forbidden part traps.
- Direct and vectored interrupts (`mtvec` mode 0 and 1).
- Branch target buffer, GShare and return stack; a second ALU late in each lane, so that an instruction can use the result of a load without a stall.
- Reset clears the predictors, which takes 4096 cycles before the first fetch.
- Instruction cache: 4 KiB, 2 ways, 32-byte lines, always on, emptied by FENCE.I.
  It fetches the next line ahead.
  There is no data cache.
  A line that came with a bus error isn't kept (our patch), so errors of fetches that were only predicted or read ahead normally do no harm.
  One case is left: software enables a memory and jumps there while the core is still reading that code from before the enable.
  A FENCE.I after the enable avoids it.

It is a netlist, `hw/vendor/vexiiriscv/VexiiRiscv.v`, made by `util/gen-vexiiriscv.sh`.
**These are fixed in the netlist**, for the Wren tops:
- the first fetch address, 0x8080;
- the memory map: which addresses are memory that can hold code, and which are peripherals.
  In memory the core reads ahead, in peripherals it doesn't.
  Any other address is an access fault, without a bus access.

## The block
- **Fetch:** the cache asks for lines, and `vexii_fetch_bridge` reads them over a 32-bit TL-UL host.
- **Data:** a 32-bit TL-UL host, two accesses at a time.
- **Start:** no fetch leaves the block until pwrmgr enables the core.
  After an integrity error or a double fault the core stops until a reset.
  To stop its fetches is not enough, because it goes on with what is in its cache.
  So `vexii_debug` also halts it, as a debugger would, but without telling the debug module.
- **Integrity:** the control bits of every response are checked, but not the data.
  This matches `rv_core_ibex` without lockstep.
  The core reads ahead, so it can read memory that was never written.
  The check bits there aren't valid, and checking them would raise a fatal alert for data that the program never uses.
  So corrupted data isn't noticed.
- **Debug:** `vexii_debug` connects the core to a debug module such as Pavona's `rv_dm`, for one hart.
  The debug module expects a halted core to run the program in its ROM, but VexiiRiscv stops fetching and takes single instructions through a port.
  So `vexii_debug` does what the program does: it reports halts, polls for work, and reads the debug module's instructions over the instruction bus and hands them over.
  These reads don't use the instruction cache, because the debug module changes its memory without telling the core.
- **`PipeLine`** adds FIFOs on both buses, for timing.
  Wren leaves it off: its main crossbar has a register on the core's requests instead.
- **Sleep:** pwrmgr sees the core asleep while it waits in WFI with nothing to wake it.
  The block also waits until there has been no fetch for 8 cycles, so that stopping the clocks doesn't cut an access in half: the core still reads ahead for a while.
- **Crash dump:** rstmgr gets what `rv_core_ibex` gives it, so software can see after a reset where the core was.
  The current PC is the last instruction that got as far as the stage where the core decides about traps.
  A load that never gets a response waits there.
  The next PC is the next fetch, which can be far ahead, or after a predicted branch.
  After a double fault the PC and address of the earlier exception are kept too.
  If an interrupt was taken in between, they are the interrupt's, as in Ibex.
  The PC and address of an exception are what the core wrote to `mepc` and `mtval`, also if software has changed those since.
  With the parameter `CrashDump` off, rstmgr gets zeros.
- **Double fault:** an exception before the MRET of an earlier one stops the core until a reset, as in `rv_core_ibex`, and sends the fatal hardware alert.
  So the crash dump keeps the first two exceptions when a trap handler itself fails again and again.
  With the parameter `HaltDoubleFault` off, the core goes on, and each further exception before an MRET moves the crash dump on by one.

## What Ibex has and this hasn't
- **Non-maskable interrupt.**
- **Jumps in the program buffer.**
  Jumps, branches and compressed instructions there are reported as exceptions.
  OpenOCD doesn't use them.
- **PMP in debug mode.**
  Ibex keeps a halted core to the PMP's locked entries, except in the debug module's memory.
  This core ignores the PMP then.
- **Misaligned loads and stores.**
  They are exceptions here, and Ibex does them, in two accesses if needed.
- Ibex's bit manipulation instructions that were never ratified, such as `crc32.w`.

## Registers
`data/rv_core_vexii.hjson` describes them.
The simulation window is at offset 0x80.

The block's speed and size are with those of the other cores in the [main README](../../../README.md#measurements).

## Tests
`dv/rv_core_vexii_tb.sv`: two memories (1 and 5 cycles), the block's registers and the bench as a second host on them.
The programs run with the pipeline off and on, and with 0 to 70% random stalls.
One model is without `CrashDump`, and one without `HaltDoubleFault`.
- `dv/test_block.S`: hart ID, `FPGA_INFO`, 120 interrupts of the three kinds, direct and vectored, WFI, sleep with the wake-up 1 to 200 cycles later and from each place in a cache line, bus errors, also with more loads behind the one that fails, and access faults, code in both memories, stores of bytes and halfwords, Zbkb and Zbkx, PMP in both modes, user mode, alerts, the crash dump (asleep, in a loop, stuck in a load, after one exception and after a double fault).
- `dv/test_icache.S`: rewritten code, and fetch errors in either half of a 64-bit beat and in the second half of an instruction.
- `dv/test_reset.S`: code that software enables before it runs it, after a reset and without one.
  Bus errors from before the enable are forgotten.
- `dv/test_halt.S`: four double faults, one of them in an interrupt taken in the handler, and an integrity error, also while a debugger has halted the core.
  The core stops, nothing starts it again, and the crash dump stays.
- `../core_dv/test_pmp.S`, as for `rv_core_kudu`: the PMP on fetches.
  Code with instructions of 2 and 4 bytes, also across boundaries, from each start into regions at each word, of each kind.
  Jumps away from a forbidden half, predicted or not, and locked entries in machine mode.
  A change of the rules counts from the next instruction on, and user mode can't make one.
- `../core_dv/test_smepmp.S`, as for `rv_core_kudu`: the PMP after a reset, and Smepmp.
  All 16 kinds of rule, with and without `mseccfg.MML`: a load, a store and a jump in each mode, and with `mstatus.MPRV`.
  What stays locked, and the bits of `mseccfg` that can't be cleared or set again.
- `../core_dv/test_zcb.S`, as for `rv_core_kudu`: each Zcb instruction with all registers and offsets, against the 32-bit instruction that it stands for, and the reserved encodings.
- `../core_dv/test_zbk.S`, as for `rv_core_kudu`: Zbkb and Zbkx against the same worked out with shifts and logic, and the reserved encodings.
- `../core_dv/test_minstret.S`, as for `rv_core_kudu`: the exact count of instructions, with branches, exceptions, failing loads and stores, and interrupts.
- `../core_dv/test_zcmp.S`, as for `rv_core_kudu`: Zcmp against a model in software, with every register list, stack size and pair of registers, then with interrupts and access faults in the middle, and the reserved encodings.
  `minstret` counts each as one instruction.
- `dv/test_debug.S`, with the bench as the debugger on `rv_dm`'s debug module: halts at random times that must not change the program's results, also in user mode, in the trap handler, in WFI and right after a reset.
  Halts and single steps among the Zcmp instructions of `../core_dv/zcmp_seq.S`, with `minstret`.
  None is found with only the stack pointer or one register of a double move changed.
  Registers, memory, single steps over other instructions, four breakpoints, `EBREAK`, changed code, exceptions and bus errors in debug mode, and access with a locked PMP.
- `../core_dv/sail/run.py vexii`, as for [`rv_core_kudu`](../rv_core_kudu/README.md#tests): random programs on the core and on Sail, compared instruction by instruction.
  `dv/vexii_tracer.sv` writes the core's side.
- `../core_dv/sail/run.py vexii --interrupts`, as for `rv_core_kudu`: with random interrupts, on the core and on Spike.
  Each program has `mtvec` in direct or in vectored mode.
  An enabled interrupt has to be taken within 16 instructions: up to 14 were seen, as the core finishes what is already in its pipeline.
- `../core_dv/check.sh vexii` runs all of these except the one with interrupts.
- Pavona's assertions are on, in the block and in the bus blocks around it (`util/verilator-assert`).
- The bench checks: no fetch before the enable, waiting requests don't change, and a loop in the cache doesn't read the bus.
  The core is never reported asleep with an access on a bus, before another one that nothing woke it for, or with a wake-up that has been there for more than a few cycles.
  After a corrupted fetch response, data response or register access it checks the alert, `ERR_STATUS` and that fetching stops.
- Not tested: JTAG and `rv_dm`'s own access to the bus, other bus hosts writing to code or data, the timer interrupt's synchroniser (everything here has one clock).
