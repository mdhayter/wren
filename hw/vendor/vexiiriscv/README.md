# VexiiRiscv, generated for Wren

`VexiiRiscv.v` is a netlist that [VexiiRiscv](https://github.com/SpinalHDL/VexiiRiscv) (MIT, see `LICENSE`) generates.
Don't edit it: `util/gen-vexiiriscv.sh` has the options, fetches the sources, applies the patches and makes it again.
With `--check` it only compares.

| repository | commit |
|---|---|
| SpinalHDL/VexiiRiscv | `35f7fa22` with the patches in `../patches/vexiiriscv` |
| SpinalHDL/SpinalHDL (its submodule `ext/SpinalHDL`) | `d6adb711` |

The patches:
- `0001`: vectored interrupts in machine mode.
- `0002`: an option for the line size of the instruction cache.
- `0003`: the instruction cache doesn't keep lines that came with a bus error.
- `0004`: for the debug module: `dscratch0` and `dscratch1`, and in debug mode the PMP lets everything through.
  The debug CSRs are illegal outside debug mode.
- `0005`: an output that says that the core waits in WFI.
- `0006`: an option for outputs for a crash dump.
- `0007`: the PMP is checked for both halves of a fetch.
  Before, code in the second half ran although it was forbidden.
- `0008`: Smepmp, and options for the PMP's values after a reset.
- `0009`: the Zcb extension.
- `0010`: the Zcmp extension.
- `0011`: load A gets a bus error while the request of load B behind it waits for the bus: B's request now stays until the bus accepts it, and only then does A trap.
  Before, B's request disappeared, which TL-UL doesn't allow.
