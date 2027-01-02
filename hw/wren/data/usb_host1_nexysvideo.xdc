## Copyright lowRISC contributors (OpenTitan project).
## Copyright Mark Hayter.
## Licensed under the Apache License, Version 2.0, see LICENSE for details.
## SPDX-License-Identifier: Apache-2.0

## The USB host's port 1, on the PMOD-USBHOST's lower USB-A (pins_nexysvideo.xdc has port 0 and the
## notes), for a build with two ports: without the port these constraints are errors.
set_property -dict { PACKAGE_PIN Y6    IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DP[1] }]; # JC1
set_property -dict { PACKAGE_PIN R6    IOSTANDARD LVCMOS33 PULLTYPE PULLDOWN } [get_ports { USB_HOST_DN[1] }]; # JC7
