## Copyright lowRISC contributors (OpenTitan project).
## Copyright zeroRISC Inc.
## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0
##
## Copied (and modified) from the rv_core_ibex entry in Pavona's hw/top_egret/data/top_egret.hjson.
    // CHERIoT-Kudu as plain RV32, with an instruction cache (hw/ip/rv_core_kudu).
    { name: "rv_core_kudu",
      type: "rv_core_kudu",
      param_decl: {
        DmBaseAddr: "tl_main_pkg::ADDR_SPACE_RV_DM__MEM",
        DmAddrMask: "tl_main_pkg::ADDR_MASK_RV_DM__MEM",
        DmHaltAddr: "tl_main_pkg::ADDR_SPACE_RV_DM__MEM + dm::HaltAddress[31:0]",
        DmExceptionAddr: "tl_main_pkg::ADDR_SPACE_RV_DM__MEM + dm::ExceptionAddress[31:0]",
        // From ROM to the end of flash.
        RetPredictBase: "tl_main_pkg::ADDR_SPACE_ROM_CTRL__ROM",
        RetPredictLimit: "tl_main_pkg::ADDR_SPACE_FLASH_CTRL__MEM + tl_main_pkg::ADDR_MASK_FLASH_CTRL__MEM + 1",
        // No pipeline stage here: the main crossbar has a register on the core's requests
        // (xbar_main.hjson.tpl).
        PipeLine: "0",
        PMPEnable: "1",
        PMPGranularity: "0",
        PMPNumRegions: "16",
        PMPRstCfg: "ibex_pmp_reset_pkg::PmpCfgRst",
        PMPRstAddr: "ibex_pmp_reset_pkg::PmpAddrRst",
        PMPRstMsecCfg: "ibex_pmp_reset_pkg::PmpMseccfgRst",
        CrashDump: "1",
        HaltDoubleFault: "1",
      },
      clock_srcs: {clk_i: "main"},
      clock_group: "infra",
      reset_connections: {rst_ni: "lc"},
      base_addr: {
        hart: "0x411F0000",
      },
      // Its description is in this repository (a link in ip/rv_core_kudu), not in Pavona's hw/ip.
      attr: "reggen_top",
      outgoing_alert: "wren",
    },
