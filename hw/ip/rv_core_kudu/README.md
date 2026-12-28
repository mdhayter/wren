# rv_core_kudu

Microsoft's CHERIoT-Kudu core as plain RV32IMC (CHERIoT off), with `kudu_icache`, on TL-UL.
It takes the place of `rv_core_ibex` in a top; it is a block of its own, with its own registers.

```sh
dv/run.sh      # lint and unit tests; about 30 s
```

## Design
- **Fetch:** Kudu's 64-bit port, then `kudu_icache`, then a 32-bit TL-UL host.
  FENCE.I empties the cache.
  The debug module's memory is never cached.
- **Data:** a 32-bit TL-UL host, one access at a time.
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
The core file is `microsoft:ip:kudu_tracer`; a test bench depends on it, the design does not.

## Tests
`dv/rv_core_kudu_tb.sv`: two memories (1 and 5 cycles), the block's registers and the bench as a second host on them.
The programs run with the pipeline and the cache off and on, without and with 40% random stalls.
One model is without `CrashDump`, and one without `HaltDoubleFault`.
- `dv/test_block.S`: hart ID, `FPGA_INFO`, 60 interrupts of the three kinds, WFI, sleep with the wake-up 1 to 200 cycles later, bus errors on load, store and fetch, 11 debug requests, one of them out of sleep (through a jump with nothing after it, as in `rv_dm`), code in both memories with the cache switched on and off, alerts, an exception in debug mode, the crash dump (asleep, in a loop, stuck in a load, after one exception and after a double fault).
- `dv/test_halt.S`: four double faults, one of them in an interrupt taken in the handler, and an integrity error: the core stops, nothing starts it again, and the crash dump stays.
- `../kudu_icache/dv/test_icache.S`: rewritten code, the uncached region, fetch errors.
- Pavona's assertions are on, in the block and in the bus blocks around it (`util/verilator-assert`).
- The bench checks: no fetch before the enable, waiting requests don't change, and a loop in the cache doesn't read the bus.
  The core is never reported asleep with an access on a bus, before another one that nothing woke it for, or with a wake-up that has been there for more than a few cycles.
  After a corrupted fetch response, data response or register access it checks the alert, `ERR_STATUS` and that fetching stops.
- `dv/check_trace.py` follows the program through each trace: addresses, instruction words (the program's, or stored by it earlier), register values, traps, interrupts and debug entries.
- `sw/device/lib/dif/dif_rv_core_kudu_unittest.cc` tests the DIF on a register model, on the host.
- Not tested: user mode, a debugger, other bus hosts writing to code or data, the timer interrupt's synchroniser (everything here has one clock), the range of return prediction (it only changes the speed).
