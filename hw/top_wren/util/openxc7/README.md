# Wren on the Nexys Video with the open-source flow (openXC7)

Copyright Mark Hayter.

The Nexys Video bitstream can also be built without Vivado: Yosys with the
[slang](https://github.com/povik/yosys-slang) front end, then
[openXC7](https://github.com/openXC7)'s nextpnr-xilinx, fasm2frames and xc7frames2bit. The Vivado
flow is unchanged and stays the default.

```sh
# Run a test on it: the flag switches the Nexys Video test environment to this bitstream, which
# the first test builds (about 10 min synthesis and 20 min place and route; 4-5 GB).
bazel test --//hw/top_wren:nexysvideo_flow=openxc7 \
  @pavona_pavona//sw/device/examples/hello_world:hello_world_fpga_nexysvideo_test_rom
```

Build the bitstream through a test target, as for Vivado's: the test rules set flags of their own,
so `bazel build //hw/top_wren/bitstream:fpga_nexysvideo_openxc7` builds a second copy in another
configuration (useful only to look at it).

## Tools

Give their locations with `--repo_env` (in a site `.bazelrc`), as for Vivado:

- `OPENXC7_ROOT`: nextpnr-xilinx, fasm2frames, xc7frames2bit and prjxray-db. nextpnr must have the
  BUFHCE region constraints (openXC7/nextpnr-xilinx e60e8b84, 2026-11-29, or later) and
  `-o pr-window`; the 2026-12-13 release tarball has neither. Tested: openXC7/distribution nightly
  `upstream-2026-12-15` (nextpnr YosysHQ/nextpnr d8de9de9, prjxray-db 8a0a5e65).
- `OSS_CAD_SUITE_ROOT`: Yosys with the slang plugin (OSS CAD Suite 2026-12-13 tested).

Without them the build stops with a message. The scripts also need the system `python3` with
PyYAML.

## What differs from the Vivado build

- **ROM:** there is no `updatemem`, so the test ROM is built in (`BootRomInitFile`) and there is
  no MMI or splice. A test that brings its own ROM cannot run on this bitstream.
- **USR_ACCESS:** xc7frames2bit writes no USR_ACCESS packet. `add_usr_access.py` adds one so that
  opentitantool's `fpga load-bitstream` and `update-usr-access` work as for Vivado's bitstreams.
- **Primitives:** `xpm_compat.sv` stands in for the two XPM memory macros prim_xilinx uses (Yosys
  has no XPM library). `gen_prim_stubs.py` writes blackbox stubs for the 7-series cells the RTL
  instantiates.
- **Clock buffers:** the RTL uses more global buffers than the device has once BUFRs become BUFGs
  (nextpnr's chipdb has no fabric route into a BUFR). Three single-load buffers become logic
  (`clock_fixes.v`), and cascaded BUFGs are merged (`collapse_bufg_cascades.py`).
- **Clock regions:** nextpnr's placer does not keep each clock region within its 12 global
  clocks, and puts most of the design in the left column. `regional_clocks.py` gives eight small
  clock domains a BUFHCE placed in a right-hand clock region, so that their loads go there.
- **Rows to avoid:** in the top and bottom clock rows the GTP transceivers cut the fabric, and the
  only left-right path is one interconnect column pair. A domain pinned there leaves the router
  stuck on that column, so none is pinned in X1Y0 or X1Y4.
- **Keep-out:** inside the top row's GTP hole there is one thin fabric column (CLBLL_L_X54Y200-249).
  Cells placed there connect only downwards and jam the bottom of the hole. nextpnr has no keep-out
  constraint, so a partial-reconfiguration window (`-o pr-window`) holding only a dummy cell
  (`keepout_cell.py`) keeps it empty. nextpnr allows one window, so the bottom hole is not covered.
- **aon clock:** clkgen makes the 250 kHz aon clock with the MMCM's CLKOUT4_CASCADE, which
  prjxray-db does not support (the output comes out at 30 MHz with no warning). `aon_divider.py`
  turns the cascade off and divides the 48 MHz clock by 192 in fabric, onto one BUFG (build copy
  only).
- **Ibex clock gate:** nextpnr times a clock behind a BUFGCE as a separate domain and leaves the
  paths into it unchecked, so with Ibex's core clock gate the Ibex <-> crossbar paths (the
  critical ones) were not timed, and some builds did not boot. `ungate_clocks.py` bypasses the
  gate in the netlist, as prim_clock_gating's `NoFpgaGate` does: Ibex's clock runs during WFI too.
- **Placement:** HeAP with congestion spreading (`--placer-heap-congestion-spread
  --placer-heap-beta 0.5`) and router2. The static placer and stronger pinning were worse.
- **Timing:** the main clock (CPU and crossbar, one domain once Ibex is ungated) reaches about
  23 MHz in nextpnr's analysis against the 25 MHz target, and the usb domain about 48 MHz; most of
  each path is routing. Timing failures are allowed so that a bitstream comes out. The maximum
  frequencies are in `fmax.txt` and `report.json` (output group `report`), the logs in output group
  `logs`.
- **Tests:** the Nexys Video board tests pass at room temperature: hello_world, the smoketests,
  the UART tests, HDC1080, usbdev and usb_ohci's register tests (32 targets). Not run: the Spansion
  flash test.
- **Source workarounds:** build.sh edits two files in its build copy only: one Ibex declaration
  initialiser that yosys-slang rejects, and one `$display` of a string parameter.

## Files

| file | what |
|---|---|
| `build.sh` | the whole flow, run by the `openxc7_bitstream` rule (`defs.bzl`) |
| `repo.bzl` | the `@openxc7_env` repository: the tool locations from `--repo_env` |
| `edam2slang.py` | FuseSoC's EDAM file to a `read_slang` command file |
| `gen_prim_stubs.py` | blackbox stubs for the 7-series primitives |
| `xpm_compat.sv` | the two XPM memory macros, for Yosys |
| `clock_fixes.v`, `bufr_to_bufg.v` | techmap rules for the clock buffers |
| `aon_divider.py` | the aon clock divided in fabric instead of the MMCM cascade |
| `drop_unused_outputs.py` | disconnects unloaded outputs of MMCME2_ADV and STARTUPE2, as Vivado does |
| `collapse_bufg_cascades.py` | merges BUFG-into-BUFG cascades |
| `ungate_clocks.py` | bypasses a clock-gate BUFGCE (Ibex's core clock gate) |
| `regional_clocks.py` | puts a placed BUFHCE in front of a clock's clock-pin loads |
| `keepout_cell.py` | adds the dummy cell for the `-o pr-window` keep-out |
| `add_usr_access.py` | adds the USR_ACCESS packet |
