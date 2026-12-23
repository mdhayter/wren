# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The Wren tops and their boards, for the templates in hw/wren.

hw/wren/templates/chiplevel.sv.tpl makes the clocks from this table, and hw/wren/top/sw/BUILD.tpl
tells the software about them, so the two can't differ.
"""

# The core of each top: its block's type and name in the top's description.
TOPS = {
    "wren": "rv_core_ibex",
    "cactuswren": "rv_core_kudu",
    "giantwren": "rv_core_vexii",
}

# clkgen_xil7series's dividers assume this VCO frequency.
VCO_MHZ = 1200

# What the tops need to know about each board, by the name of the chip-level target:
#   title        the board's name
#   part         its FPGA, as Vivado names it
#   device_type  its kDeviceType in the software
#   clk_in_diff  the board clock is a differential pair (IO_CLK_P/IO_CLK_N)
#   clk_in_mhz   its frequency
#   clk_fb_mult  clkgen's MMCM multiplier, for VCO_MHZ
#   main_divide  clkgen's main clock divider from VCO_MHZ, by core (24: 50 MHz, 26: 46.2 MHz,
#                31: 38.7 MHz). On the Artix-7 of the Nexys Video only VexiiRiscv meets
#                timing at 50 MHz. All use more effort there (hw/wren/util/vivado_effort.tcl)
#   io_divide    the same for the IO clock (48: 25 MHz), which the peripherals' clocks are made
#                from and the flash controller runs on (its longest path is about 38 ns on the
#                Artix-7)
#   vadj_mv      the board has a VADJ rail that the design sets (VADJ_EN and
#                SET_VADJ, as on Digilent boards), and its voltage in mV; None:
#                no such rail, or left at the board's default
#   tusb1210     the board has a TI TUSB1210 ULPI PHY for the FPGA (used through
#                usb_ulpi_fs_serial), for one of the USB roles below
#   usbdev       usbdev's PHYs, one of:
#                ["pmod"]              D+, D- and the pull-up on the FPGA's own
#                                      pins (any of the USB device Pmods: the
#                                      connector is a matter for the XDC)
#                ["pmod", "tusb1210"]  both, chosen at reset by USB_PHY_SEL
#                ["tusb1106"]          a TUSB1106 transceiver on a Pmod (the USB
#                                      PHY PMOD), with separate transmit and
#                                      receive signals
#   usb_host     what each of usb_ohci's root-hub ports is on, from port 0:
#                "tusb1210" (port 0 only), "pmod" (a USB-A Pmod on the FPGA's own
#                pins, USB_HOST_DP/USB_HOST_DN) or None (tied off)
BOARDS = {
    "genesys2": {
        "title": "Genesys 2",
        "part": "xc7k325tffg900-2",
        "device_type": "kDeviceFpgaGenesys2",
        "clk_in_diff": True,
        "clk_in_mhz": 200,
        "clk_fb_mult": 6,
        "main_divide": {
            "rv_core_ibex": 24,
            "rv_core_kudu": 24,
            "rv_core_vexii": 24
        },
        "io_divide": 24,
        "vadj_mv": None,
        "tusb1210": True,
        "usbdev": ["pmod"],
        "usb_host": ["tusb1210", None],
    },
    "nexysvideo": {
        "title": "Nexys Video",
        "part": "xc7a200tsbg484-1",
        "device_type": "kDeviceFpgaNexysVideo",
        "clk_in_diff": False,
        "clk_in_mhz": 100,
        "clk_fb_mult": 12,
        "main_divide": {
            "rv_core_ibex": 31,
            "rv_core_kudu": 26,
            "rv_core_vexii": 24
        },
        "io_divide": 48,
        "vadj_mv": 3300,
        "tusb1210": False,
        "usbdev": ["tusb1106"],
        "usb_host": ["pmod", "pmod"],
    },
}


def main_hz(board: str, core: str) -> int:
    """The main clock of a board's build with a core, in Hz (rounded to a whole number)."""
    return round(VCO_MHZ * 1000 * 1000 / BOARDS[board]["main_divide"][core])


def io_hz(board: str) -> int:
    """The IO clock of a board, in Hz (rounded to a whole number)."""
    return round(VCO_MHZ * 1000 * 1000 / BOARDS[board]["io_divide"])
