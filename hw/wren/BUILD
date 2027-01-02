# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# What the Wren tops share.

package(default_visibility = ["//visibility:public"])

exports_files(["rtl/jtag_id_pkg.sv"])

# Only what FuseSoC and Verilator read, as in the tops' rtl_files.
filegroup(
    name = "rtl_files",
    srcs = glob([
        "*.core",
        "data/**",
        "rtl/**",
        "util/*.tcl",
    ]) + [
        "//hw/ip/usb_ohci:rtl_files",
        # Vendored code the tops use (usb_ohci's netlists, usb_ehci, the TUSB1210 bridge).
        "//hw/vendor:rtl_files",
    ],
)

# A core file in each directory that FuseSoC has to search for the shared cores.
filegroup(
    name = "cores",
    srcs = [
        "jtag_id_pkg.core",
        "//hw/ip/usb_ohci:usb_ohci.core",
        # usb_ohci needs its netlists' core.
        "//hw/vendor:cores",
    ],
)
