# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# The device libraries of ${top}'s FPGA builds: the shared sources in hw/wren/sw, with this top's
# clocks from util/wren_boards.py.

package(default_visibility = ["//visibility:public"])
% for name, info in boards.BOARDS.items():

_CLOCKS_${name.upper()} = [
    "WREN_DEVICE_TYPE=${info["device_type"]}",
    "WREN_MAIN_HZ=${boards.main_hz(name, core)}",
]

cc_library(
    name = "arch_fpga_${name}",
    srcs = ["//hw/wren/sw/arch:device_fpga.c"],
    local_defines = _CLOCKS_${name.upper()},
    deps = [
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/arch:uart",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/silicon_creator/lib/drivers:ibex",
    ],
)

cc_library(
    name = "dt_fpga_${name}",
    srcs = ["//hw/wren/sw/dt:fpga.c"],
    local_defines = _CLOCKS_${name.upper()},
    deps = [
        "@pavona_pavona//hw/top/dt:api",
        "@pavona_pavona//sw/device/lib/base:macros",
    ],
)
% endfor
