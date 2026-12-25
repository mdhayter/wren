# Top Wren

Wren with Ibex: PMP, an instruction cache and a debug module, with flash and a set of peripherals, but no OTP, life cycle controller, alert handler or cryptographic blocks.
[Cactuswren](../top_cactuswren/README.md) and [Giantwren](../top_giantwren/README.md) are the same with other cores; all are written from the templates in `hw/wren`.
The [README](../../README.md) of this repository says how to build and test them.

`util/regen.sh` writes a table of the memory and peripheral addresses, `doc/memory_map.md`.
There is no memory at address 0, so that software's null pointers cause an error at once.
