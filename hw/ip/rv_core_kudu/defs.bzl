# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
load("@pavona_pavona//rules/pavona:hw.bzl", "pavona_ip")

RV_CORE_KUDU = pavona_ip(
    name = "rv_core_kudu",
    hjson = "@@//hw/ip/rv_core_kudu/data:rv_core_kudu.hjson",
)
