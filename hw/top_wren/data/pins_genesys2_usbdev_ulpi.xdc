## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0

## The Genesys 2's Pmod pins for chip_wren_genesys2_usbdev_ulpi, whose usbdev can
## use the TUSB1210. The rest are in pins_genesys2.xdc.

## usb_ohci's ports on the PMOD-USBHOST in Pmod JA, in the same Pmod positions as
## on the Nexys Video's JC: port 0 its upper USB-A port, port 1 its lower, each
## with D+ in the top row and D- below it. No series resistors on the module or on
## JA; the FPGA's pull-downs stand in for the host's 15 kohm.
set_property -dict { PACKAGE_PIN U28   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DP[0] }]; # JA2
set_property -dict { PACKAGE_PIN T23   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DN[0] }]; # JA8
set_property -dict { PACKAGE_PIN U27   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DP[1] }]; # JA1
set_property -dict { PACKAGE_PIN T22   IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DN[1] }]; # JA7

## Spare GPIO 21 on Pmod JD8
set_property -dict { PACKAGE_PIN Y26   IOSTANDARD LVCMOS33 } [get_ports { IOR6 }];  # JD8

## i2c0 on Pmod JD 9-10, below rv_dm's JTAG, as on the Nexys Video's JA
set_property -dict { PACKAGE_PIN V22   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOB11 }]; # SCL
set_property -dict { PACKAGE_PIN W21   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOB12 }]; # SDA
