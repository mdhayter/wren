# rv_core_vexii

The [VexiiRiscv](https://github.com/SpinalHDL/VexiiRiscv) core on TL-UL.
It takes the place of `rv_core_ibex` in a top; it is a block of its own, with its own registers.

```sh
dv/run.sh      # lint and unit tests; about 20 s
```

## The core
- 32-bit, in order, two instructions at a time.
- RV32IMC with Zba, Zbb, Zbc, Zbs, Zbkb and Zbkx, machine and user modes.
- PMP with 16 entries, 4 bytes and up. After reset it lets user mode reach everything; Ibex's lets it reach nothing.
- Direct and vectored interrupts (`mtvec` mode 0 and 1).
- Branch target buffer, GShare and return stack; a second ALU late in each lane, so that an instruction can use the result of a load without a stall.
- Reset clears the predictors, which takes 4096 cycles before the first fetch.
- Instruction cache: 4 KiB, 2 ways, 32-byte lines, always on, emptied by FENCE.I. It fetches the next line ahead. There is no data cache.
  A line that came with a bus error isn't kept (our patch), so errors of fetches that were only predicted or read ahead normally do no harm.
  One case is left: software enables a memory and jumps there while the core is still reading that code from before the enable. A FENCE.I after the enable avoids it.

It is a netlist, `hw/vendor/vexiiriscv/VexiiRiscv.v`, made by `util/gen-vexiiriscv.sh`.
**These are fixed in the netlist**, for the Wren tops:
- the first fetch address, 0x8080;
- the memory map: which addresses are memory that can hold code, and which are peripherals. In memory the core reads ahead, in peripherals it doesn't. Any other address is an access fault, without a bus access.

## The block
- **Fetch:** the cache asks for lines, and `vexii_fetch_bridge` reads them over a 32-bit TL-UL host.
- **Data:** a 32-bit TL-UL host, two accesses at a time.
- **Start:** no fetch leaves the block until pwrmgr enables the core.
  After an integrity error the core never fetches again until reset.
- **Integrity:** the control bits of every response are checked, but not the data. This matches `rv_core_ibex` without lockstep.
  The core reads ahead, so it can read memory that was never written. The check bits there aren't valid, and checking them would raise a fatal alert for data that the program never uses.
  So corrupted data isn't noticed.
- **`PipeLine`** adds FIFOs on both buses, for timing.
  Wren leaves it off: its main crossbar has a register on the core's requests instead.

## What Ibex has and this hasn't
- **Debug.** On the TODO list. Currently a debugger can't halt the core. A top's `rv_dm` still answers on JTAG and can read memory, but the block ignores its debug request.
  VexiiRiscv's own debug support works only with SpinalHDL's debug module, and isn't in the netlist.
- **Sleep and crash dump.** On the TODO list. Currently the signals to pwrmgr and rstmgr are constant, so the chip can't enter low power, even when the core waits in WFI, and a reset leaves no crash information.
- **Non-maskable interrupt.**
- Smepmp, Zcb, Zcmp, and Ibex's bit manipulation instructions that were never ratified, such as `crc32.w`.

## Registers
`data/rv_core_vexii.hjson` describes them.
The simulation window is at offset 0x80.

The block's speed and size are with those of the other cores in the [main README](../../../README.md#measurements).

## Tests
`dv/rv_core_vexii_tb.sv`: two memories (1 and 5 cycles), the block's registers and the bench as a second host on them.
The programs run with the pipeline off and on, and with 0 to 70% random stalls.
- `dv/test_block.S`: hart ID, `FPGA_INFO`, 120 interrupts of the three kinds, direct and vectored, WFI, bus errors and access faults, code in both memories, stores of bytes and halfwords, Zbkb and Zbkx, PMP in both modes, user mode, alerts.
- `dv/test_icache.S`: rewritten code, and fetch errors in either half of a 64-bit beat and in the second half of an instruction.
- `dv/test_reset.S`: code that software enables before it runs it, after a reset and without one. Bus errors from before the enable are forgotten.
- The bench checks: no fetch before the enable, waiting requests don't change, and a loop in the cache doesn't read the bus.
  After a corrupted fetch response, data response or register access it checks the alert, `ERR_STATUS` and that fetching stops.
- Not tested: other bus hosts writing to code or data, the timer interrupt's synchroniser (everything here has one clock).
