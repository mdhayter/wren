CAPI=2:
# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Copied (and modified) from Pavona's
# hw/top_scafi_deprecated/top_scafi_deprecated.core.
name: "lowrisc:systems:top_${top}:0.1"
description: "Technology-independent Wren toplevel"
filesets:
  files_rtl_generic:
    depend:
      - lowrisc:${top}_ip:pwrmgr_pkg
      - lowrisc:egret_ip:alert_handler_pkg
      - lowrisc:systems:top_${top}_ast_pkg
      - lowrisc:${top}_constants:top_racl_pkg
      # Manually instantiated
      - lowrisc:ip:rv_dm
      - lowrisc:ip:tlul
      - lowrisc:prim:all
      - lowrisc:prim:ram_1p_adv
      - lowrisc:prim:ram_1p_scr
      - lowrisc:ip:sram_ctrl
      # Instantiated by topgen
      - lowrisc:ip:uart:0.1
      - lowrisc:ip:rv_timer
      - lowrisc:ip:spi_device
      - lowrisc:ip:spi_host
      - lowrisc:ip:i2c
      - lowrisc:ip:entropy_src
      - lowrisc:ip:flash_macro_wrapper
      - lowrisc:ip:hmac
      - lowrisc:ip:kmac
      - lowrisc:ip:keymgr
      - lowrisc:ip:lc_ctrl
      - lowrisc:ip:usbdev
      - lowrisc:ip:${boards.USB_HOST}
      - lowrisc:top_${top}:xbar_main
      - lowrisc:top_${top}:xbar_peri
      - lowrisc:${top}_ip:clkmgr
      - lowrisc:${top}_ip:flash_ctrl
      - lowrisc:${top}_ip:pinmux
      - lowrisc:${top}_ip:pwrmgr
      - lowrisc:${top}_ip:rstmgr
      - lowrisc:${top}_ip:rv_plic
      - lowrisc:${top}_ip:gpio
      - lowrisc:${top}_ip:pwm
% if core == "rv_core_ibex":
      - lowrisc:${top}_ip:rv_core_ibex
% else:
      - lowrisc:ip:${core}
% endif
      - lowrisc:ip:rom_ctrl
      - lowrisc:ip:aon_timer
      - lowrisc:tlul:headers
      - lowrisc:systems:top_${top}_pkg
      - lowrisc:wren_constants:jtag_id_pkg
% if core != "rv_core_vexii":
      - lowrisc:constants:top_${top}_ibex_pmp_reset_pkg
% endif
      - lowrisc:${top}_constants:top_pkg
    files:
      - rtl/autogen/top_${top}.sv
    file_type: systemVerilogSource

  files_rtl_testing:
    depend:
      - lowrisc:${top}_constants:testing_rnd_cnst_pkg

  files_rtl_tapeout:
    depend:
      - lowrisc:${top}_constants:prod_rnd_cnst_pkg

  files_verilator_waiver:
    depend:
      # common waivers
      - lowrisc:lint:common
      - lowrisc:lint:comportable
    files:
      - lint/top_${top}.vlt
    file_type: vlt

  files_ascentlint_waiver:
    depend:
      # common waivers
      - lowrisc:lint:common
      - lowrisc:lint:comportable
    files:
      - lint/top_${top}.waiver
    file_type: waiver

  files_veriblelint_waiver:
    depend:
      # common waivers
      - lowrisc:lint:common
      - lowrisc:lint:comportable
    files:
      - lint/top_${top}.vbl
    file_type: veribleLintWaiver


  files_slang_waiver:
    depend:
      # common waivers
      - lowrisc:lint:common
      - lowrisc:lint:comportable

parameters:
  SYNTHESIS:
    datatype: bool
    paramtype: vlogdefine


targets:
  default: &default_target
    filesets:
      - tool_verilator    ? (files_verilator_waiver)
      - tool_ascentlint   ? (files_ascentlint_waiver)
      - tool_veriblelint  ? (files_veriblelint_waiver)
      - tool_slang        ? (files_slang_waiver)
      - fileset_tapeout   ? (files_rtl_tapeout)
      - "!fileset_tapeout ? (files_rtl_testing)"
      - files_rtl_generic
    toplevel: top_${top}

  sim:
    default_tool: icarus
    filesets:
      - fileset_tapeout   ? (files_rtl_tapeout)
      - "!fileset_tapeout ? (files_rtl_testing)"
      - files_rtl_generic
    toplevel: top_${top}

  lint:
    <<: *default_target
    default_tool: verilator
    parameters:
      - SYNTHESIS=true
    tools:
      verilator:
        mode: lint-only
        verilator_options:
          - "-Wall"
