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
