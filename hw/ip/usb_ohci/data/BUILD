# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load("@pavona_pavona//rules:autogen.bzl", "pavona_ip_c_header_rule")

package(default_visibility = ["//visibility:public"])

# The block's own description (usb_ohci.hjson); the controller's registers are described apart,
# below, and are no input to the hardware.
filegroup(
    name = "all_files",
    srcs = glob(
        ["**"],
        exclude = ["ohci.hjson"],
    ),
)

# The controller's operational registers, in the block's `ohci` window (description only: the
# vendored controller implements them). Software includes "ohci_regs.h".
pavona_ip_c_header_rule(
    name = "ohci_c_regs",
    hjson = "ohci.hjson",
    ip = "ohci",
)
