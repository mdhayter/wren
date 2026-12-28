## Copyright lowRISC contributors (OpenTitan project).
## Copyright zeroRISC Inc.
## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0
##
## Copied (and modified) from the rv_core_ibex entry in Pavona's hw/top_egret/data/top_egret.hjson.
    // VexiiRiscv (hw/ip/rv_core_vexii).
    { name: "rv_core_vexii",
      type: "rv_core_vexii",
      // No pipeline stage in the block: the main crossbar has a register on the core's requests
      // (xbar_main.hjson.tpl).
      param_decl: {
        PipeLine: "0",
        CrashDump: "1",
        HaltDoubleFault: "1",
        DmBaseAddr: "tl_main_pkg::ADDR_SPACE_RV_DM__MEM",
      },
      clock_srcs: {clk_i: "main"},
      clock_group: "infra",
      reset_connections: {rst_ni: "lc"},
      base_addr: {
        hart: "0x411F0000",
      },
      // Its description is in this repository (a link in ip/rv_core_vexii), not in Pavona's hw/ip.
      attr: "reggen_top",
      outgoing_alert: "wren",
    },
