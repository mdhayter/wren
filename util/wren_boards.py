# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""The Wren tops and their boards, for the templates in hw/wren.

hw/wren/templates/chiplevel.sv.tpl makes the clocks from this table, and hw/wren/top/sw/BUILD.tpl
tells the software about them, so the two can't differ.
"""

import os

# The core of each top: its block's type and name in the top's description.
TOPS = {
    "wren": "rv_core_ibex",
    "cactuswren": "rv_core_kudu",
    "giantwren": "rv_core_vexii",
}

# The cores' names, for people.
CORE_NAMES = {
    "rv_core_ibex": "Ibex",
    "rv_core_kudu": "Kudu",
    "rv_core_vexii": "VexiiRiscv",
}

# The USB host's controller, in every top:
#   usb_ehci  hw/vendor/usb_ehci, with one port
#   usb_ohci  hw/ip/usb_ohci, with two ports, and about a third of usb_ehci's size
# util/regen.sh has to run after a change. WREN_USB_HOST in its environment goes before this.
USB_HOST = os.environ.get("WREN_USB_HOST", "usb_ehci")
assert USB_HOST in ("usb_ehci", "usb_ohci"), f"no such USB host: {USB_HOST}"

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
#   usb_host     for each controller, what its root-hub ports are on, from port 0:
#                "tusb1210" (port 0 of usb_ohci only), "pmod" (a USB-A Pmod on
#                the FPGA's own pins, USB_HOST_DP/USB_HOST_DN) or None (tied off)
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
        # usb_ehci isn't on the TUSB1210 yet.
        "usb_host": {
            "usb_ehci": [None],
            "usb_ohci": ["tusb1210", None],
        },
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
        "usbdev": ["pmod"],
        "usb_host": {
            "usb_ehci": ["pmod"],
            "usb_ohci": ["pmod", "pmod"],
        },
    },
}


def uses_tusb1210(board: str) -> bool:
    """Whether the USB host or usbdev uses the board's TUSB1210."""
    phys = BOARDS[board]["usb_host"][USB_HOST] + BOARDS[board]["usbdev"]
    return "tusb1210" in phys


def main_hz(board: str, core: str) -> int:
    """The main clock of a board's build with a core, in Hz (rounded to a whole number)."""
    return round(VCO_MHZ * 1000 * 1000 / BOARDS[board]["main_divide"][core])


def io_hz(board: str) -> int:
    """The IO clock of a board, in Hz (rounded to a whole number)."""
    return round(VCO_MHZ * 1000 * 1000 / BOARDS[board]["io_divide"])
