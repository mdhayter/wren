## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0

## The 60 MHz clock of usb_ehci's PHY side, for a build with usb_ehci as the USB
## host: without it nothing uses this MMCM output, and the clock doesn't exist.
## Read after clocks.xdc, which names the other outputs. Asynchronous to every
## other clock.
create_generated_clock -name clk_usb_60 [get_pin clkgen/pll/CLKOUT3]
set_clock_groups -asynchronous -group clk_usb_60 -group [get_clocks -filter {NAME != clk_usb_60}]
