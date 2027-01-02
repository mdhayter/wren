## Copyright lowRISC contributors (OpenTitan project).
## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0

## The pins of the Genesys 2's TUSB1210 USB PHY, for a build in which a USB role uses it: without its
## ports these constraints are errors. Its clock is in clocks_genesys2.xdc.

## The TUSB1210 ULPI PHY, through its 6-pin serial mode: the USB host's
## (usb_ohci) port, in USB-A J7, when the top has one; otherwise usbdev's, in
## USB OTG J6. Bank 32, 1.8 V. ULPI_CLK is the PHY's 60 MHz output (MRCC pin).
set_property -dict { PACKAGE_PIN AD18  IOSTANDARD LVCMOS18 } [get_ports { ULPI_CLK }];
set_property -dict { PACKAGE_PIN AE14  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[0] }];
set_property -dict { PACKAGE_PIN AE15  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[1] }];
set_property -dict { PACKAGE_PIN AC15  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[2] }];
set_property -dict { PACKAGE_PIN AC16  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[3] }];
set_property -dict { PACKAGE_PIN AB15  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[4] }];
set_property -dict { PACKAGE_PIN AA15  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[5] }];
set_property -dict { PACKAGE_PIN AD14  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[6] }];
set_property -dict { PACKAGE_PIN AC14  IOSTANDARD LVCMOS18 } [get_ports { ULPI_DATA[7] }];
set_property -dict { PACKAGE_PIN Y16   IOSTANDARD LVCMOS18 } [get_ports { ULPI_DIR }];
set_property -dict { PACKAGE_PIN AA16  IOSTANDARD LVCMOS18 } [get_ports { ULPI_NXT }];
set_property -dict { PACKAGE_PIN AA17  IOSTANDARD LVCMOS18 } [get_ports { ULPI_STP }];
set_property -dict { PACKAGE_PIN AB14  IOSTANDARD LVCMOS18 } [get_ports { ULPI_RESET_N }];
## FT2232H channel A ADBUS6 (PROG_D6): USB_PHY_SEL, latched at reset. Pulled
## down: the Dual USB PMOD unless the host drives it high.
set_property -dict { PACKAGE_PIN AA28  IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_PHY_SEL }];
## The USB-A VBUS switch's overcurrent flag (VBUSOC, active low, open drain:
## pulled up here).
set_property -dict { PACKAGE_PIN AF16  IOSTANDARD LVCMOS18 PULLTYPE PULLUP } [get_ports { USB_VBUSOC_N }];
