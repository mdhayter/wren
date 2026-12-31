# Top Giantwren

Wren with [VexiiRiscv](https://github.com/SpinalHDL/VexiiRiscv) in place of Ibex: 32-bit, two instructions at a time, with branch prediction.
Everything else is the same as in [Wren](../top_wren/README.md): all the tops are written from the templates in `hw/wren`.

The giant wren (*Campylorhynchus chiapensis*) is the largest wren, and a relative of the cactus wren.

The core is in the block [`rv_core_vexii`](../ip/rv_core_vexii/README.md), which says what it has and what Ibex has that it doesn't.

Differences that software sees:
- It has PMP with Smepmp and vectored interrupts, as Ibex.
  Pavona's test framework uses the vectors on both.
- A misaligned load or store is an exception.
  Ibex and Kudu do it, in two accesses if needed.
- User mode can read the counters, if `mcounteren` allows it.

The core's memory map is fixed in its netlist: after a change of the top's memory map, run `util/gen-vexiiriscv.sh`.

`util/regen.sh` writes a table of the memory and peripheral addresses, `doc/memory_map.md`.
