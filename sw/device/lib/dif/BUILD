# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load("@pavona_pavona//rules/pavona:defs.bzl", "PAVONA_CPU")

package(default_visibility = ["//visibility:public"])

# Device interface functions for blocks that Pavona doesn't have, at the paths they would have
# there.
cc_library(
    name = "usb_ohci",
    srcs = ["dif_usb_ohci.c"],
    hdrs = ["dif_usb_ohci.h"],
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "//hw/top_wren/ip/usb_ohci/data:ohci_c_regs",
        "@pavona_pavona//hw/top:usb_ohci_c_regs",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/dif:base",
        "@pavona_pavona//sw/device/lib/dif/autogen:usb_ohci",
    ],
)
