CAPI=2:
# Copyright lowRISC contributors (OpenTitan project).
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Copied (and modified) from Pavona's
# hw/top_scafi_deprecated/top_scafi_deprecated_scan_role_pkg.core.
name: "lowrisc:${top}_systems:scan_role_pkg:0.1"
description: "Open-source place-holder for scanrole parameters"

filesets:
  files_rtl:
    depend:
      - lowrisc:egret_systems:scan_role_pkg

targets:
  default: &default_target
    filesets:
      - files_rtl
