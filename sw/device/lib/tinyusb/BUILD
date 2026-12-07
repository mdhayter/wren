# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load("@pavona_pavona//rules/pavona:defs.bzl", "PAVONA_CPU")

package(default_visibility = ["//visibility:public"])

# TinyUSB's host stack and OHCI driver (the @tinyusb external repository), configured for usb_ohci
# (tusb_config.h) with the platform hooks for Ibex (tusb_pavona.c): one library, so the hooks the
# stack calls are always linked.
cc_library(
    name = "tinyusb",
    srcs = [
        "tusb_pavona.c",
        "@tinyusb//:host_srcs",
    ],
    hdrs = [
        "libc/inttypes.h",
        "libc/string.h",
        "tusb_config.h",
    ],
    # TinyUSB's own code: not held to Pavona's warnings.
    copts = ["-w"],
    includes = [
        ".",
        "libc",
    ],
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "@pavona_pavona//hw/top:usb_ohci_c_regs",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:math",
        "@pavona_pavona//sw/device/lib/base:memory",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@tinyusb//:hdrs",
    ],
)

# The same with hub support (TinyUSB's hub driver, up to CFG_TUH_DEVICE_MAX devices behind it).
cc_library(
    name = "tinyusb_hub",
    srcs = [
        "tusb_pavona.c",
        "@tinyusb//:host_srcs",
    ],
    hdrs = [
        "libc/inttypes.h",
        "libc/string.h",
        "tusb_config.h",
    ],
    # TinyUSB's own code: not held to Pavona's warnings.
    copts = ["-w"],
    # Also for the code that uses it: the configuration must agree everywhere.
    defines = ["CFG_TUH_HUB=1"],
    includes = [
        ".",
        "libc",
    ],
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "@pavona_pavona//hw/top:usb_ohci_c_regs",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:math",
        "@pavona_pavona//sw/device/lib/base:memory",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@tinyusb//:hdrs",
    ],
)
