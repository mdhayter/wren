# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Tests of Wren's own blocks, which Pavona's tests don't cover.

load("@pavona_pavona//rules/pavona:defs.bzl", "fpga_params", "pavona_test")

package(default_visibility = ["//visibility:public"])

# usb_ohci with its PHY, and a device directly on any root port for the port reset (board setup in
# the test). FPGA only: Verilator has no PHY, so its PHY side stays in reset.
pavona_test(
    name = "usb_ohci_smoketest",
    srcs = ["usb_ohci_smoketest.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_test_rom": None,
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
    },
    deps = [
        "//hw/top_wren/ip/usb_ohci/data:ohci_c_regs",
        "//sw/device/lib/dif:usb_ohci",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:hart",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# usb_ohci's controller against its register description (ohci.hjson): reset values,
# read/write and read-only bits, software reset. Needs no PHY or device, so it runs in Verilator too.
pavona_test(
    name = "usb_ohci_csr_test",
    srcs = ["usb_ohci_csr_test.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_test_rom": None,
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
        "//hw/top_wren:sim_verilator": None,
    },
    deps = [
        "//hw/top_wren/ip/usb_ohci/data:ohci_c_regs",
        "//sw/device/lib/dif:usb_ohci",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack on usb_ohci: enumerate a full-speed flash drive (any make) directly on a
# root port (board setup as for usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_enum_test",
    srcs = ["usb_ohci_tinyusb_enum_test.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_test_rom": None,
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
    },
    deps = [
        "//sw/device/lib/tinyusb",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack on both of usb_ohci's root ports: a device or hub enumerated on each, directly
# or behind a hub (board setup as for usb_ohci_smoketest). Only where both ports have pins: not the
# genesys2 target, whose second port has none.
pavona_test(
    name = "usb_ohci_tinyusb_two_port_test",
    srcs = ["usb_ohci_tinyusb_two_port_test.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
    },
    deps = [
        "//sw/device/lib/dif:usb_ohci",
        "//sw/device/lib/tinyusb:tinyusb_hub",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack and hub driver on usb_ohci: a hub on a root port with a full-speed flash
# drive and a low-speed HID device (a keyboard) behind it (board setup as for usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_hub_test",
    srcs = ["usb_ohci_tinyusb_hub_test.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_test_rom": None,
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
    },
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_hub",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's mass storage class driver on usb_ohci: read a flash drive's first block and check its
# partition table, the drive directly on a root port or behind a hub there (board setup as for
# usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_msc_test",
    srcs = ["usb_ohci_tinyusb_msc_test.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_test_rom": None,
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
    },
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_hub_msc",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's HID class driver on usb_ohci: a boot keyboard directly on a root port or behind a hub
# there, its LEDs flashed by SET_REPORT (board setup as for usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_hid_test",
    srcs = ["usb_ohci_tinyusb_hid_test.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_test_rom": None,
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
    },
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# Manual: echo what is typed on a keyboard on usb_ohci (directly on a root port or behind a hub
# there) to the UART until Enter (board setup as for usb_ohci_smoketest). Someone has to type
# within two minutes.
pavona_test(
    name = "usb_ohci_tinyusb_keyboard_echo_test",
    srcs = ["usb_ohci_tinyusb_keyboard_echo_test.c"],
    exec_env = {
        "//hw/top_wren:fpga_genesys2_test_rom": None,
        "//hw/top_wren:fpga_genesys2_usbdev_ulpi_test_rom": None,
        "//hw/top_wren:fpga_nexysvideo_test_rom": None,
    },
    fpga = fpga_params(
        tags = ["manual"],
        timeout = "long",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)
