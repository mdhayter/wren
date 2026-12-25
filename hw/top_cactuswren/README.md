# Top Cactuswren

Wren with Microsoft's [CHERIoT-Kudu](https://github.com/microsoft/cheriot-kudu) core in place of Ibex, as plain RV32IMC (CHERIoT off) with an instruction cache.
Everything else is the same as in [Wren](../top_wren/README.md): both are written from the templates in `hw/wren`.

The core is in the block [`rv_core_kudu`](../ip/rv_core_kudu/README.md), and its cache is [`kudu_icache`](../ip/kudu_icache/README.md).
[Notes on Kudu](../ip/rv_core_kudu/doc/notes.md) compares it with Ibex. The [main README](../../README.md#measurements) has the measurements.

Differences that software sees:
- Kudu has no physical memory protection (PMP) and takes all interrupts and exceptions at one address.
- It has no sleep signal, so the chip doesn't enter low power, and there is no crash dump.
- The test ROM switches the instruction cache on, through a register of the core's block.

`dv/rom_test/run.sh` runs a small program from ROM in the Verilator model, without Pavona's software.
It is the first thing to try after a change of the core or the crossbar.

`util/regen.sh` writes a table of the memory and peripheral addresses, `doc/memory_map.md`.
