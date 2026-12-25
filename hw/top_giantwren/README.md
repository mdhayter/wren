# Top Giantwren

Wren with [VexiiRiscv](https://github.com/SpinalHDL/VexiiRiscv) in place of Ibex: 32-bit, two instructions at a time, with branch prediction.
Everything else is the same as in [Wren](../top_wren/README.md): both are written from the templates in `hw/wren`.

The giant wren (*Campylorhynchus chiapensis*) is the largest wren, and a relative of the cactus wren.

The core is in the block [`rv_core_vexii`](../ip/rv_core_vexii/README.md), which says what it has and what Ibex has that it doesn't.

Differences that software sees:
- **A debugger can't halt the core.** `rv_dm` is there, answers on JTAG and can read memory, but VexiiRiscv needs a debug module of its own.
- The core has no sleep signal, so the chip doesn't enter low power, and there is no crash dump.
- It has PMP and vectored interrupts, as Ibex. Pavona's test framework uses vectored interrupts only on Ibex, so on this top it takes all of them at one address (to change that is on the TODO list).

The core's memory map is fixed in its netlist: after a change of the top's memory map, run `util/gen-vexiiriscv.sh`.

`util/regen.sh` writes a table of the memory and peripheral addresses, `doc/memory_map.md`.
