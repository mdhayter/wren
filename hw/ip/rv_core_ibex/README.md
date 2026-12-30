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
- `PAVONA=<checkout> ../core_dv/check.sh ibex` runs all of these.
- Not tested: debug mode, alerts, lockstep, dummy instructions and the rest of the block around the core.

**They need an Ibex with fixes** that Pavona's vendored copy lacks, for interrupts in the middle of Zcmp instructions and for `minstret`.
The branch `ibex-counter-fixes` of [the Pavona fork](https://github.com/mdhayter/pavona/tree/ibex-counter-fixes) has them; `PAVONA=<checkout> dv/run.sh` takes Ibex from there.
Without them `test_minstret.S`, `test_zcmp.S` and many random programs fail.
Wren's software uses neither, as it is compiled without Zcmp.
