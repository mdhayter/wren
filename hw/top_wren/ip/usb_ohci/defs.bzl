# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
load("@pavona_pavona//rules/pavona:hw.bzl", "pavona_ip")

USB_OHCI = pavona_ip(
    name = "usb_ohci",
    hjson = "@@//hw/top_wren/ip/usb_ohci/data:usb_ohci.hjson",
)
