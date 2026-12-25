CAPI=2:
# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
name: "lowrisc:systems:chip_${top}_${board}:0.1"
description: "${top.capitalize()} toplevel for the Digilent ${boards.BOARDS[board]["title"]} board"

filesets:
  files_rtl_${board}:
    depend:
      - lowrisc:prim_xilinx:prim_xilinx_default_pkg
      - lowrisc:systems:top_${top}:0.1
      - lowrisc:systems:top_${top}_pkg
      - lowrisc:systems:top_${top}_ast
% if boards.BOARDS[board]["tusb1210"]:
      - lowrisc:ip:usb_ulpi_fs_serial
% endif
      - lowrisc:systems:clkgen_xil7series
      - lowrisc:systems:top_egret_padring
      - lowrisc:ip:flash_macro_wrapper_reg_top
      - lowrisc:egret_systems:scan_role_pkg
      - lowrisc:prim_xilinx:all
    files:
      - rtl/autogen/chip_${top}_${board}.sv
    file_type: systemVerilogSource

  files_board:
    depend:
      - lowrisc:systems:wren_board_${board}
% if core == "rv_core_vexii" and board == "nexysvideo":
    # After the board's own files
    files:
      - util/vivado_effort.tcl: { file_type: tclSource }
% endif

parameters:
  # XXX: This parameter needs to be absolute, or relative to the *.runs/synth_1
  # directory. It's best to pass it as absolute path when invoking fusesoc, e.g.
  # --BootRomInitFile=$PWD/build-bin/sw/device/lib/testing/test_rom/test_rom_fpga_${board}.32.vmem
  # XXX: The VMEM file should be added to the sources of the Vivado project to
  # make the Vivado dependency tracking work. However this requires changes to
  # fusesoc first.
  BootRomInitFile:
    datatype: str
    description: Boot ROM initialization file in 32 bit vmem hex format
    default: ""
    paramtype: vlogparam
  AST_BYPASS_CLK:
    datatype: bool
    paramtype: vlogdefine
  SYNTHESIS:
    datatype: bool
    paramtype: vlogdefine

targets:
  default: &default_target
    filesets:
      - files_rtl_${board}
    toplevel: chip_${top}_${board}
    parameters:
      - AST_BYPASS_CLK=true

  synth:
    default_tool: vivado
    filesets:
      - files_rtl_${board}
      - files_board
    toplevel: chip_${top}_${board}
    parameters:
      - BootRomInitFile
      - AST_BYPASS_CLK=true
    tools:
      vivado:
        part: "${boards.BOARDS[board]["part"]}" # ${boards.BOARDS[board]["title"]}

  lint:
    <<: *default_target
    default_tool: verilator
    parameters:
      - SYNTHESIS=true
      - AST_BYPASS_CLK=true
    tools:
      verilator:
        mode: lint-only
        verilator_options:
          - "-Wall"
