# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

"""TinyUSB's host stack and OHCI driver, built for usb_ohci."""

load("@pavona_pavona//rules/pavona:defs.bzl", "PAVONA_CPU")

def tinyusb_library(name, hub = False, msc = False, hid = False, **kwargs):
    """A TinyUSB host library for usb_ohci, with its configuration and platform hooks.

    One library per set of drivers, so that each test image carries only what it needs. The
    drivers are turned on with defines that also reach the code using the library, so the
    configuration agrees everywhere.

    Args:
      name: the library's name.
      hub: with TinyUSB's hub driver (CFG_TUH_HUB).
      msc: with the mass storage class driver (CFG_TUH_MSC).
      hid: with the HID class driver, for up to 4 HID interfaces (CFG_TUH_HID): a keyboard often
        has two.
      **kwargs: passed to cc_library.
    """
    srcs = ["tusb_pavona.c", "@tinyusb//:host_srcs"]
    defines = []
    if hub:
        defines.append("CFG_TUH_HUB=1")
    if msc:
        srcs.append("@tinyusb//:msc_host_srcs")
        defines.append("CFG_TUH_MSC=1")
    if hid:
        srcs.append("@tinyusb//:hid_host_srcs")
        defines.append("CFG_TUH_HID=4")
    native.cc_library(
        name = name,
        srcs = srcs,
        hdrs = [
            "libc/inttypes.h",
            "libc/string.h",
            "tusb_config.h",
        ],
        # TinyUSB's own code: not held to Pavona's warnings.
        copts = ["-w"],
        defines = defines,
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
        **kwargs
    )
