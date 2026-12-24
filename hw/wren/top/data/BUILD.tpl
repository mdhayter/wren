# Copyright lowRISC contributors (OpenTitan project).
# Copyright zeroRISC Inc.
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Copied and modified from hw/top_egret/data/BUILD.

package(default_visibility = ["//visibility:public"])

load("//hw/top_${top}/data/autogen:defs.bzl", "${top.upper()}_IPS")
load("@pavona_pavona//rules:autogen.bzl", "pavona_completecfg", "pavona_top_host_desc")
load("@pavona_pavona//rules:files.bzl", "copy_files")

filegroup(
    name = "all_files",
    srcs = glob(
        ["**"],
        exclude = ["BUILD"],
    ),
)

filegroup(
    name = "doc_files",
    srcs = glob(["**/*.hjson"]),
)

filegroup(
    name = "top_xbar_hjsons",
    srcs = glob(["xbar*.hjson"]),
)

pavona_completecfg(
    "completecfg",
    data = [
        ":top_xbar_hjsons",
        "//hw/top_${top}/ip:block_descriptions",
    ],
    seed = ":top_${top}_seed.testing.hjson",
    top = ":top_${top}.hjson",
)

copy_files(
    name = "gen_completecfg",
    srcs = [":completecfg"],
    dest = "hw/top_${top}/data/autogen",
    tags = ["manual"],
)

# Hjson descriptions of the top's IP blocks, as gen_top_host.py expects them.
filegroup(
    name = "host_desc_inputs",
    srcs = [ip.attrs["hjson"] for ip in ${top.upper()}_IPS] + [
        "//hw/top_${top}/ip:block_descriptions",
    ],
)

pavona_top_host_desc(
    name = "host_desc",
    completecfg = ":completecfg",
    ip_descriptions = [":host_desc_inputs"],
    jtag_id_pkg = "//hw/wren:rtl/jtag_id_pkg.sv",
)

copy_files(
    name = "gen_host_desc",
    srcs = [":host_desc"],
    dest = "hw/top_${top}/data/autogen",
    tags = ["manual"],
)
