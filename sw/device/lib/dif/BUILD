# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load("@pavona_pavona//hw/top:defs.bzl", "ALL_IP_NAMES")

package(default_visibility = ["//visibility:public"])

# Device interface functions for blocks that Pavona doesn't have, at the paths they would have
# there.
cc_library(
    name = "rv_core_kudu",
    srcs = ["dif_rv_core_kudu.c"],
    hdrs = ["dif_rv_core_kudu.h"],
    deps = [
        "@pavona_pavona//hw/top:rv_core_kudu_c_regs",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/dif:base",
        "@pavona_pavona//sw/device/lib/dif/autogen:rv_core_kudu",
    ],
)

# The USB host's controller is one of these (USB_HOST in util/wren_boards.py). The other one's
# registers are in no top, so it has no library.
USB_HOST_DEPS = {
    "usb_ehci": [],
    "usb_ohci": ["//hw/ip/usb_ohci/data:ohci_c_regs"],
}

USB_HOSTS = [ip for ip in USB_HOST_DEPS if ip in ALL_IP_NAMES]

[
    cc_library(
        name = ip,
        srcs = ["dif_{}.c".format(ip)],
        hdrs = ["dif_{}.h".format(ip)],
        deps = USB_HOST_DEPS[ip] + [
            "@pavona_pavona//hw/top:{}_c_regs".format(ip),
            "@pavona_pavona//sw/device/lib/base:bitfield",
            "@pavona_pavona//sw/device/lib/base:macros",
            "@pavona_pavona//sw/device/lib/base:mmio",
            "@pavona_pavona//sw/device/lib/dif:base",
            "@pavona_pavona//sw/device/lib/dif/autogen:{}".format(ip),
        ],
    )
    for ip in USB_HOSTS
]

# The top that is built has to have the block: --config=kudu for rv_core_kudu.
[
    cc_test(
        name = "{}_unittest".format(ip),
        srcs = [
            "dif_{}_unittest.cc".format(ip),
            "@pavona_pavona//sw/device/lib/dif/autogen:{}_unittest".format(ip),
        ],
        deps = [
            ":{}".format(ip),
            "@googletest//:gtest_main",
            "@pavona_pavona//sw/device/lib/dif:test_base",
        ],
    )
    for ip in ["rv_core_kudu"] + USB_HOSTS
]
