# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

package(default_visibility = ["//visibility:public"])

# Vendored code (never edit a copy: change it upstream and re-vendor, see the *.vendor.hjson):
# - usb_ulpi_fs_serial/: the TUSB1210 serial-mode bridge, from github.com/mdhayter/usb-ulpi-fs-serial;
# - spinal_usb_ohci/: the UsbOhciWren netlists, from github.com/mdhayter/spinal-usb-ohci (gen-wren/),
#   with its core file and lint waivers here beside it (spinal_usb_ohci.core, lint/;
# - usb_ehci/: the USB 2.0 EHCI host controller, from github.com/mdhayter/usb_host, without its tests;
# - microsoft_kudu/: the CHERIoT-Kudu core and its tracer, from github.com/microsoft/cheriot-kudu with
#   the patches in patches/microsoft_kudu/, its core files and lint waivers beside it in the same way;
# - vexiiriscv/: the VexiiRiscv core, a netlist that util/gen-vexiiriscv.sh makes.
filegroup(
    name = "rtl_files",
    srcs = glob([
        "usb_ulpi_fs_serial/**",
        "spinal_usb_ohci/**",
        "usb_ehci/**",
        "lint/**",
        "*.core",
    ]),
)

# Each core apart, so that a change to it rebuilds only the tops that have it.
filegroup(
    name = "microsoft_kudu_files",
    srcs = glob(["microsoft_kudu/**"]),
)

# A core file at the top of hw/vendor, so that FuseSoC searches all of it (the bridge's cores
# in usb_ulpi_fs_serial/ included).
filegroup(
    name = "cores",
    srcs = ["spinal_usb_ohci.core"],
)

filegroup(
    name = "vexiiriscv_files",
    srcs = glob(["vexiiriscv/**"]),
)
