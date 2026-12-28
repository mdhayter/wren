# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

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

cc_library(
    name = "usb_ohci",
    srcs = ["dif_usb_ohci.c"],
    hdrs = ["dif_usb_ohci.h"],
    deps = [
        "//hw/ip/usb_ohci/data:ohci_c_regs",
        "@pavona_pavona//hw/top:usb_ohci_c_regs",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/dif:base",
        "@pavona_pavona//sw/device/lib/dif/autogen:usb_ohci",
    ],
)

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
    for ip in [
        "rv_core_kudu",
        "usb_ohci",
    ]
]
