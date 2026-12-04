# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

package(default_visibility = ["//visibility:public"])

# Vendored code (never edit a copy: change it upstream and re-vendor, see the *.vendor.hjson):
# - usb_ulpi_fs_serial/: the TUSB1210 serial-mode bridge, from github.com/mdhayter/usb-ulpi-fs-serial;
# - spinal_usb_ohci/: the UsbOhciWren netlists, from github.com/mdhayter/spinal-usb-ohci (gen-wren/),
#   with its core file and lint waivers here beside it (spinal_usb_ohci.core, lint/).
filegroup(
    name = "rtl_files",
    srcs = glob([
        "usb_ulpi_fs_serial/**",
        "spinal_usb_ohci/**",
        "lint/**",
        "*.core",
    ]),
)

# A core file at the top of hw/vendor, so that FuseSoC searches all of it (the bridge's cores
# in usb_ulpi_fs_serial/ included).
filegroup(
    name = "cores",
    srcs = ["spinal_usb_ohci.core"],
)
