# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

package(default_visibility = ["//visibility:public"])

# The TUSB1210 serial-mode bridge, vendored from github.com/mdhayter/usb-ulpi-fs-serial
# (usb_ulpi_fs_serial.vendor.hjson; never edit the copy, change it there and re-vendor).
filegroup(
    name = "rtl_files",
    srcs = glob(["usb_ulpi_fs_serial/**"]),
)

# A core file in its directory, so that FuseSoC searches it for the bridge's cores.
filegroup(
    name = "cores",
    srcs = ["usb_ulpi_fs_serial/usb_ulpi_fs_serial.core"],
)
