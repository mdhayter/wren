# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Copied (and modified) from Pavona's hw/top_scafi_deprecated/ip/ast/BUILD.

package(default_visibility = ["//visibility:public"])

filegroup(
    name = "rtl_files",
    srcs = glob(
        ["**"],
        exclude = [
            "dv/**",
            "doc/**",
            "README.md",
            "BUILD",
            "defs.bzl",
        ],
    ) + [
        "//hw/top_${top}/ip/ast/data:all_files",
    ],
)
