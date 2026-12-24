// Copyright lowRISC contributors (OpenTitan project).
// Copyright zeroRISC Inc.
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
{ name: "main",
  type: "xbar",
  clock_primary: "clk_main_i", // Main clock, used in sockets
  other_clock_list: [ "clk_fixed_i", "clk_io_i", "clk_usb_i" ] // Secondary clocks used by specific nodes
  reset_primary: "rst_main_ni", // Main reset, used in sockets
  other_reset_list: [ "rst_fixed_ni", "rst_io_ni", "rst_usb_ni" ] // Secondary clocks used by specific nodes

  nodes: [
    { name:  "${core}.corei",
      type:  "host",
      addr_space: "hart",
      clock: "clk_main_i",
      reset: "rst_main_ni",
      pipeline: false

    },
    { name:  "${core}.cored",
      type:  "host",
      addr_space: "hart",
      clock: "clk_main_i",
      reset: "rst_main_ni",
      pipeline: false
    },
    { name:      "rv_dm.sba",
      type:      "host",
      addr_space: "hart",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      req_fifo_pass: false,
      rsp_fifo_pass: false,
    },
    { name:      "usb_ohci.dma",
      type:      "host",
      addr_space: "hart",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      pipeline:  false
    },
    { name:      "rom_ctrl.rom",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      pipeline:  false,
    },
    { name:      "rom_ctrl.regs",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      pipeline:  false,
    },
    { name:      "rv_dm.regs",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      req_fifo_pass: false,
      rsp_fifo_pass: false,
    },
    { name:      "rv_dm.mem",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      req_fifo_pass: false,
      rsp_fifo_pass: false,
    },
    { name:      "peri",
      type:      "device",
      clock:     "clk_fixed_i",
      reset:     "rst_fixed_ni",
      pipeline:  false,
    },
    // Flash is on the IO clock, behind asynchronous FIFOs. They are 4 deep because an instruction
    // cache miss fetches several words in a row: at depth 1 each would wait for the one before it
    // to cross and its response to come back.
    { name:      "flash_ctrl.core",
      type:      "device",
      clock:     "clk_io_i",
      reset:     "rst_io_ni",
      cdc_depth: "4",
      pipeline:  false,
    },
    { name:      "flash_macro_wrapper",
      type:      "device",
      clock:     "clk_io_i",
      reset:     "rst_io_ni",
      cdc_depth: "4",
      pipeline:  false,
    },
    { name:      "flash_ctrl.mem",
      type:      "device",
      clock:     "clk_io_i",
      reset:     "rst_io_ni",
      cdc_depth: "4",
      pipeline:  false,
    },
    { name:      "rv_plic",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      inst_type: "rv_plic",
      pipeline:  false,
    },
    { name:      "${core}.cfg",
      type:      "device",
      clock:     "clk_main_i"
      reset:     "rst_main_ni"
      pipeline:  false,
    },
    { name:      "sram_ctrl_main.regs",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      pipeline: false
    },
    { name:      "sram_ctrl_main.ram",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      pipeline: false
    },
    { name:      "usbdev",
      type:      "device",
      clock:     "clk_usb_i",
      reset:     "rst_usb_ni",
      pipeline:  false
    },
    { name:      "usb_ohci",
      type:      "device",
      clock:     "clk_main_i",
      reset:     "rst_main_ni",
      pipeline:  false
    },
  ],
  connections: {
    ${core}.corei:  ["rom_ctrl.rom", "rv_dm.mem", "sram_ctrl_main.ram", "flash_ctrl.mem"],
    ${core}.cored:  [
      "rom_ctrl.rom", "rom_ctrl.regs", "rv_dm.mem", "rv_dm.regs",
      "sram_ctrl_main.ram", "flash_ctrl.mem", "peri", "flash_ctrl.core", "flash_macro_wrapper",
      "rv_plic", "sram_ctrl_main.regs",
      "${core}.cfg", "usb_ohci", "usbdev"
    ],
    rv_dm.sba: [
      "rom_ctrl.rom", "rom_ctrl.regs", "rv_dm.mem", "rv_dm.regs",
      "sram_ctrl_main.ram", "flash_ctrl.mem", "peri", "flash_ctrl.core", "flash_macro_wrapper",
      "rv_plic", "sram_ctrl_main.regs",
      "${core}.cfg", "usb_ohci", "usbdev"
    ],
    // The USB host's DMA: the main SRAM only (not flash, ROM or registers), where software puts
    // the controller's descriptors and buffers.
    usb_ohci.dma: ["sram_ctrl_main.ram"],
  },
}
