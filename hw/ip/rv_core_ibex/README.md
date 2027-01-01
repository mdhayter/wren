# rv_core_ibex: tests of Ibex

The block `rv_core_ibex` is Pavona's, and Wren's default top uses it as it is.
Only tests of the core are here, for `ibex_top` with the parameters that Wren gives it.

## Tests
`dv/run.sh`, with Verilator, needs what the unit test of [`rv_core_kudu`](../rv_core_kudu/README.md#tests) needs.
`dv/rv_core_ibex_tb.sv`: two memories (1 and 5 cycles) and the bench's registers.
The programs run with the cache off and on, without and with random stalls.
- `../core_dv/test_pmp.S`, `test_smepmp.S`, `test_zcb.S`, `test_zbk.S`, `test_minstret.S` and `test_zcmp.S`, as for `rv_core_kudu`.
  Without the reserved encodings of Zbkb and Zbkx: Ibex runs some of them, which are instructions of a draft of the bit manipulation extension.
- `../core_dv/sail/run.py ibex`, as for `rv_core_kudu`: random programs on the core and on Sail, compared instruction by instruction.
- `../core_dv/sail/run.py ibex --interrupts`: random programs with random interrupts, on the core and on Spike (`../core_dv/spike/build.sh` builds it).
  The core's trace says when it took an interrupt and what was pending.
  Spike then has to take the same one, and all instructions after it have to agree, with `mepc`, `mcause`, `mtval` and `mstatus`, which the handler reads.
  The part of a Zcmp instruction that ran before an interrupt may only have done what the whole one does again.
  The bench checks that an enabled interrupt is taken within four instructions.
  Not checked: what `mip` reads.
- `../core_dv/check.sh ibex` runs all of these except the one with interrupts.
- Not tested: debug mode, alerts, lockstep, dummy instructions and the rest of the block around the core.

**They need an Ibex with fixes** for interrupts in the middle of Zcmp instructions and for `minstret`.
The Pavona branch that Wren builds from has them, upstream Pavona doesn't yet; `PAVONA=<checkout> dv/run.sh` takes Ibex from another checkout.
Without them `test_minstret.S`, `test_zcmp.S` and many random programs fail.
Wren's software uses neither, as it is compiled without Zcmp.
