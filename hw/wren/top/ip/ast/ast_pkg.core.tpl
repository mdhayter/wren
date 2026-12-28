CAPI=2:
# Copyright lowRISC contributors (OpenTitan project).
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Copied (and modified) from Pavona's hw/top_egret/ip/ast/ast_pkg.core.
name: "lowrisc:systems:top_${top}_ast_pkg"
description: "Analog sensor top (AST) wrapper package"
virtual:
  - lowrisc:systems:ast_pkg

filesets:
  files_rtl:
    depend:
      - lowrisc:${top}_constants:top_pkg
      - lowrisc:ip:lc_ctrl_pkg
    files:
      - rtl/ast_pkg.sv
    file_type: systemVerilogSource

targets:
  default:
    filesets:
      - files_rtl
