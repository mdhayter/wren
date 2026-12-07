# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load(":defs.bzl", "tinyusb_library")

package(default_visibility = ["//visibility:public"])

# TinyUSB's host stack and OHCI driver (the @tinyusb external repository), configured for usb_ohci
# (tusb_config.h) with the platform hooks for Ibex (tusb_pavona.c), one library per set of drivers:
# each is one library, so the hooks the stack calls are always linked.
tinyusb_library(name = "tinyusb")

tinyusb_library(
    name = "tinyusb_hub",
    hub = True,
)

tinyusb_library(
    name = "tinyusb_hub_msc",
    hub = True,
    msc = True,
)

tinyusb_library(
    name = "tinyusb_hub_hid",
    hid = True,
    hub = True,
)
