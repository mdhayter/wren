#!/bin/bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build Wren's Nexys Video bitstream with the open-source flow (openXC7): FuseSoC setup of the chip's
# Vivado `synth` target for its file list, yosys-slang and synth_xilinx, nextpnr-xilinx, then FASM ->
# frames -> .bit with a USR_ACCESS packet. The test ROM is built in (BootRomInitFile), as there is no
# updatemem. See README.md. Run alone: about 10 min synthesis and 20 min P&R, 4-5 GB.
#
# Usage: build.sh <out dir> <test ROM .32.vmem> <fusesoc> <fusesoc config> <cores-root list file>
#                 <system VLNV> <xdc> ...
# Environment: OPENXC7_ROOT (nextpnr-xilinx, fasm2frames, xc7frames2bit and prjxray-db; nextpnr
# with BUFHCE region constraints, openXC7/nextpnr-xilinx e60e8b84 or later), OSS_CAD_SUITE_ROOT
# (Yosys with the slang plugin). Outputs in <out dir>: wren.bit, report.json, fmax.txt, logs.
set -euo pipefail
# A failed Bazel action keeps none of its files: show the step and the end of the newest log (the
# Python steps write their errors to stderr already).
trap 'rc=$?; echo "build.sh: line $LINENO failed (exit $rc): $BASH_COMMAND" >&2;
  log=$(ls -t "${B:-.}"/*.log "${B:-.}"/*.out 2>/dev/null | head -n 1);
  [ -n "$log" ] && { echo "--- tail of $log" >&2; tail -n 40 "$log" >&2; }' ERR
HERE="$(cd "$(dirname "$0")" && pwd)"
: "${OPENXC7_ROOT:?set OPENXC7_ROOT (--repo_env)}" "${OSS_CAD_SUITE_ROOT:?set OSS_CAD_SUITE_ROOT (--repo_env)}"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
ROM="$(realpath "$2")"
FUSESOC="$(realpath "$3")"
FUSESOC_CFG="$(realpath "$4")"
CORES_ROOTS=()
while read -r d; do CORES_ROOTS+=("--cores-root=$(realpath "$d")"); done < "$5"
SYSTEM="$6"
shift 6
XDCS=()
for x in "$@"; do XDCS+=("$(realpath "$x")"); done
PART=xc7a200tsbg484-1
TOP=chip_wren_nexysvideo
PRJXRAY_DB_DIR="$OPENXC7_ROOT/share/nextpnr/external/prjxray-db"
B="$OUT/build"
W="$B/lowrisc_systems_${TOP}_0.1/synth-vivado"
mkdir -p "$B"
cd "$B"

### Front end: file list from FuseSoC, elaboration with yosys-slang, synth_xilinx.
"$FUSESOC" --config="$FUSESOC_CFG" "${CORES_ROOTS[@]}" run --setup --target=synth \
  --build-root="$B" "$SYSTEM" > fusesoc.log 2>&1
install -m 644 "$ROM" boot_rom.32.vmem
PRIMS="BUFG BUFGCE BUFGMUX BUFHCE BUFR IBUF IOBUF MMCME2_ADV STARTUPE2 USR_ACCESSE2"
python3 -I "$HERE/edam2slang.py" "$W" wren.f "BootRomInitFile=\"$B/boot_rom.32.vmem\""
python3 -I "$HERE/gen_prim_stubs.py" "$OSS_CAD_SUITE_ROOT/share/yosys/xilinx" prim_stubs.sv $PRIMS

# Ibex declares 'logic unused_scramble_inputs = <expr>;', an initial value in SV, which yosys-slang
# rejects; make it an assignment in the build copy only.
sed -i 's/^\(\s*\)logic unused_scramble_inputs = /\1logic unused_scramble_inputs;\n\1assign unused_scramble_inputs = /' \
  "$(grep '/ibex_top.sv$' wren.f)"
# The aon clock's MMCM cascade (CLKOUT4_CASCADE) is not in prjxray-db: divide in fabric instead.
python3 -I "$HERE/aon_divider.py" "$(grep '/clkgen_xil7series.sv$' wren.f)"
# prim_util_memload.svh prints the init file name with $display, and yosys-slang can't format a
# string parameter at synthesis; drop the message (the $readmemh stays) in the build copy only.
sed -i '/\$display("Initializing memory %m from file/d' \
  "$W/src/lowrisc_prim_util_memload_0/rtl/prim_util_memload.svh"

# Clock buffers: single-load global buffers become logic (rv JTAG TCK buffer -> one LUT;
# spi_device passthrough SCK gate -> one LUT; AST clk_aon_n mux -> one flop), then the BUFRs become
# BUFGs (no fabric route into a BUFR in nextpnr's chipdb). Keeps the design within 32 BUFGs.
CLOCK_FIXES="c:*u_pinmux_jtag_buf_rv*bufg_i c:*u_pt_sck_cg*u_bufgce c:*u_clk_aon_inv*bufgmux_i"
# Known issues downgraded to warnings: the padring's pad numbers (index-oob), sram_ctrl's InstSize
# (implicit-port-type-mismatch); the chip template uses clkgen signals before declaring them.
CHTYPE=""
for p in $PRIMS; do CHTYPE+="chtype -map ${p}_BB $p; "; done
/usr/bin/time -v -o synth_time.txt "$OSS_CAD_SUITE_ROOT/bin/yosys" -m slang -l synth.log -q -p "\
  read_slang -F wren.f $HERE/xpm_compat.sv prim_stubs.sv --allow-use-before-declare \
  -Wno-error=index-oob -Wno-error=implicit-port-type-mismatch --top $TOP; \
  hierarchy -top $TOP; flatten; $CHTYPE hierarchy -top $TOP -purge_lib; \
  techmap -map $HERE/clock_fixes.v $CLOCK_FIXES; techmap -map $HERE/bufr_to_bufg.v t:BUFR; \
  synth_xilinx -flatten -abc9 -arch xc7 -top $TOP; \
  tee -q -o synth_stat.txt stat; write_json $TOP.json" > /dev/null

### Netlist changes for nextpnr.
cat "${XDCS[@]}" > wren.xdc
# Unloaded outputs of the wrapped primitives would reach the router as driven nets (router1 fails on
# MMCME2_ADV CLKOUT3B); disconnect them as Vivado does.
python3 -I "$HERE/drop_unused_outputs.py" "$TOP.json" "$TOP.drop.json" MMCME2_ADV STARTUPE2 \
  > drop_unused_outputs.txt
# BUFG-into-BUFG cascades are the same clock: merge them, so fewer global clock nets compete for each
# clock region's 12.
python3 -I "$HERE/collapse_bufg_cascades.py" "$TOP.drop.json" "$TOP.collapse.json" \
  > collapse_bufg_cascades.txt
# nextpnr times a clock behind a BUFGCE as a domain of its own and leaves the paths into it
# unchecked: with Ibex's core clock gate in place, the Ibex <-> crossbar paths (the critical ones)
# were not timed and whether a build booted was down to placement. Bypass the gate, as
# prim_clock_gating's NoFpgaGate does (Ibex's clock then runs during WFI too).
python3 -I "$HERE/ungate_clocks.py" "$TOP.collapse.json" "$TOP.ungate.json" \
  u_core.core_clock_gate_i.gen_gate.gen_bufgce.u_bufgce > ungate_clocks.txt
# nextpnr's placer packs the left column past 12 global clocks per region: give small domains a
# BUFHCE LOC'd in a right-hand region with spare clocks (BUFHCE_X1Y12-23 = X1Y1, X1Y24-35 = X1Y2,
# X1Y36-47 = X1Y3), so their loads stay there. Not X1Y0 or X1Y4: the GTP quads cut the fabric there
# and the only left-right path is one interconnect column pair, which router2 cannot clear. The last
# is spi_device's CSB clock, made in logic, named by its pad (regional_clocks.py 'bufg-from:').
python3 -I "$HERE/regional_clocks.py" "$TOP.ungate.json" "$TOP.regional.json" \
  'top_wren.u_spi_device.clk_spi_out_buf=BUFHCE_X1Y1' \
  'ast_base_clks[1]=BUFHCE_X1Y36' \
  'ast_base_clks[2]=BUFHCE_X1Y37' \
  'clkmgr_aon_clocks[15]=BUFHCE_X1Y38' \
  'clkmgr_aon_clocks[7]=BUFHCE_X1Y12' \
  'clkmgr_aon_clocks[8]=BUFHCE_X1Y13' \
  'clkmgr_aon_clocks[9]=BUFHCE_X1Y14' \
  'bufg-from:u_padring.gen_dio_pads[11].u_dio_pad.gen_input_only.in=BUFHCE_X1Y26' \
  > regional_clocks.txt
# The GTPs leave a hole in the middle of the top clock-region row with one thin fabric column inside
# (CLBLL_L_X54Y200-249, grid x135-137): cells placed there connect only downwards, and their nets
# jam the bottom of the hole. Keep it empty with a partial-reconfiguration window that holds only a
# dummy cell (nextpnr allows one window, so the bottom hole's column is not covered).
KEEPOUT=__keepout_dummy
python3 -I "$HERE/keepout_cell.py" "$TOP.regional.json" "$TOP.pnr.json" "$KEEPOUT" > keepout.txt

### Place and route, bitstream. HeAP's congestion spreading at beta 0.5 and router2 are what route
# Wren; timing failures are allowed (the maximum frequencies are in fmax.txt and report.json).
/usr/bin/time -v -o pnr_time.txt "$OPENXC7_ROOT/bin/nextpnr-xilinx" --device "$PART" \
  --json "$TOP.pnr.json" -o xdc=wren.xdc -o fasm=wren.fasm --report report.json \
  --log pnr.log --threads 16 --router router2 \
  --placer-heap-congestion-spread --placer-heap-beta 0.5 --timing-allow-fail \
  -o pr-window=135,0,137,51 -o "pr-cells=$KEEPOUT" > pnr.out 2>&1
grep -E "Max frequency|Hold/min time violations" pnr.out | tail -n 40 > fmax.txt || true
"$OPENXC7_ROOT/bin/fasm2frames" --part "$PART" --db-root "$PRJXRAY_DB_DIR/artix7" \
  wren.fasm > wren.frames
"$OPENXC7_ROOT/bin/xc7frames2bit" --part_file "$PRJXRAY_DB_DIR/artix7/$PART/part.yaml" \
  --part_name "$PART" --frm_file wren.frames --output_file wren-noaxss.bit
# The USR_ACCESS packet opentitantool needs (fpga load-bitstream, update-usr-access).
python3 -I "$HERE/add_usr_access.py" wren-noaxss.bit "$OUT/wren.bit"
cp report.json fmax.txt "$OUT/"
mkdir -p "$OUT/logs"
cp fusesoc.log synth.log synth_stat.txt synth_time.txt pnr.log pnr_time.txt regional_clocks.txt \
  drop_unused_outputs.txt collapse_bufg_cascades.txt ungate_clocks.txt keepout.txt "$OUT/logs/"
