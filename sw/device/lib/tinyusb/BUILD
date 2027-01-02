# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load(":defs.bzl", "tinyusb_library")

package(default_visibility = ["//visibility:public"])

# TinyUSB's host stack and drivers (the @tinyusb external repository), configured for a controller
# (tusb_config.h) with the platform hooks for Ibex (tusb_pavona*.c), one library per controller and
# set of class drivers: each is one library, so the hooks the stack calls are always linked.
[
    tinyusb_library(
        name = "tinyusb_" + host + suffix,
        hid = "hid" in suffix,
        host = "usb_" + host,
        hub = "hub" in suffix,
        msc = "msc" in suffix,
    )
    for host in [
        "ehci",
        "ohci",
    ]
    for suffix in [
        "",
        "_hub",
        "_hub_hid",
        "_hub_msc",
    ]
]
