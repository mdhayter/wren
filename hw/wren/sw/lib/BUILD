# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load("@pavona_pavona//hw/top:defs.bzl", "pavona_select_top")
load("@pavona_pavona//rules/pavona:defs.bzl", "PAVONA_CPU")

package(default_visibility = ["//visibility:public"])

# The core's clock as measured, and the time since the start.
cc_library(
    name = "core_clock",
    srcs = ["core_clock.c"],
    hdrs = ["core_clock.h"],
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:csr",
        "@pavona_pavona//sw/device/lib/base:math",
        "@pavona_pavona//sw/device/lib/dif:rv_timer",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
    ],
)

# The temperature from a PmodHYGRO, if there is one.
cc_library(
    name = "hdc1080",
    srcs = ["hdc1080.c"],
    hdrs = ["hdc1080.h"],
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/dif:i2c",
        "@pavona_pavona//sw/device/lib/dif:pinmux",
        "@pavona_pavona//sw/device/lib/runtime:hart",
        "@pavona_pavona//sw/device/lib/testing:i2c_testutils",
        "@pavona_pavona//sw/device/lib/testing:test_pinout_intf",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
    ],
)

# The board's OLED on spi_host1, and what is drawn on it: a wren, the top, its core and its clock.
cc_library(
    name = "oled",
    srcs = ["oled.c"],
    hdrs = ["oled.h"],
    # No default: a new top must say what to show.
    local_defines = pavona_select_top(
        {
            "wren": [
                "WREN_TOP=wren",
                "WREN_CORE=Ibex",
            ],
            "cactuswren": [
                "WREN_TOP=cactuswren",
                "WREN_CORE=Kudu",
            ],
            "giantwren": [
                "WREN_TOP=giantwren",
                "WREN_CORE=VexiiRiscv",
            ],
        },
        [],
    ),
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:memory",
        "@pavona_pavona//sw/device/lib/dif:gpio",
        "@pavona_pavona//sw/device/lib/dif:pinmux",
        "@pavona_pavona//sw/device/lib/dif:spi_host",
        "@pavona_pavona//sw/device/lib/runtime:hart",
        "@pavona_pavona//sw/device/lib/runtime:print",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
    ],
)
