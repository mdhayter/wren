CAPI=2:
# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Copied (and modified) from Pavona's hw/top_egret/ibex_pmp_reset_pkg.core.

name: "lowrisc:constants:top_${top}_ibex_pmp_reset_pkg"
description: "Top-level specific PMP reset settings"

filesets:
  files_rtl:
    depend:
      - lowrisc:ip:rv_core_ibex_pkg
    files:
      - rtl/ibex_pmp_reset_pkg.sv
    file_type: systemVerilogSource

targets:
  default:
    filesets:
      - files_rtl
