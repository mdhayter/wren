## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0

## The Genesys 2's Pmod pins for chip_wren_genesys2, whose USB host is on the
## TUSB1210. The rest are in pins_genesys2.xdc.

## Spare GPIO 21 on Pmod JA7
set_property -dict { PACKAGE_PIN T22   IOSTANDARD LVCMOS33 } [get_ports { IOR6 }];  # JA7

## i2c0 on Pmod JA 3-4, as Mocha. The FPGA pull-ups help over the long tracks.
set_property -dict { PACKAGE_PIN T26   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOB11 }]; # SCL
set_property -dict { PACKAGE_PIN T27   IOSTANDARD LVCMOS33 PULLTYPE PULLUP } [get_ports { IOB12 }]; # SDA
