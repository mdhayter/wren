# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Copied (and modified) from Pavona's
# hw/top_scafi_deprecated/ip/sensor_ctrl/BUILD.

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
        ],
        # Only the BUILD file is here; the data are in data/.
        allow_empty = True,
    ) + [
        "//hw/top_${top}/ip/sensor_ctrl/data:all_files",
    ],
)
