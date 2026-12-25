# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# The device libraries of ${top}'s FPGA builds: the shared sources in hw/wren/sw, with this top's
# clocks from util/wren_boards.py.

% if core == "rv_core_kudu":
load("@bazel_skylib//rules:common_settings.bzl", "bool_flag")
% endif
% if core != "rv_core_ibex":
load("@pavona_pavona//rules/pavona:defs.bzl", "PAVONA_CPU")

% endif
package(default_visibility = ["//visibility:public"])
% for name, info in boards.BOARDS.items():

_CLOCKS_${name.upper()} = [
    "WREN_DEVICE_TYPE=${info["device_type"]}",
    "WREN_MAIN_HZ=${boards.main_hz(name, core)}",
    "WREN_IO_HZ=${boards.io_hz(name)}",
]

cc_library(
    name = "arch_fpga_${name}",
    srcs = ["//hw/wren/sw/arch:device_fpga.c"],
    local_defines = _CLOCKS_${name.upper()},
    deps = [
        "@pavona_pavona//sw/device/lib/arch:device",
% if core == "rv_core_ibex":
        "@pavona_pavona//sw/device/lib/arch:uart",
% else:
        "@pavona_pavona//sw/device/lib/arch:stub",
% endif
        "@pavona_pavona//sw/device/lib/base:macros",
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
% if core != "rv_core_ibex":

# Pavona's own is for Ibex: the test status goes to a register of the core's block.
cc_library(
    name = "arch_sim_verilator",
    srcs = ["//hw/wren/sw/arch:device_sim_verilator.c"],
    local_defines = ["WREN_${core.upper()}"],
    deps = [
        "@pavona_pavona//hw/top:${core}_c_regs",
        "@pavona_pavona//hw/top:top_lib",
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/arch:stub",
        "@pavona_pavona//sw/device/lib/base:macros",
    ],
)
% endif
% if core == "rv_core_kudu":

# The test ROM switches the core's instruction cache on. Off: --no//hw/top_${top}/sw:kudu_icache
bool_flag(
    name = "kudu_icache",
    build_setting_default = True,
)

config_setting(
    name = "kudu_icache_on",
    flag_values = {":kudu_icache": "True"},
)

# What the test ROM does for the core: see sw/device/lib/testing/test_rom/test_rom_core.h.
cc_library(
    name = "test_rom_core",
    srcs = ["//hw/wren/sw:test_rom_core_kudu.c"],
    local_defines = select({
        ":kudu_icache_on": ["WREN_KUDU_ICACHE=1"],
        "//conditions:default": ["WREN_KUDU_ICACHE=0"],
    }),
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "//sw/device/lib/dif:rv_core_kudu",
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_rom:test_rom_core_intf",
    ],
)
% endif
% if core == "rv_core_vexii":

# What the test ROM does for the core: see sw/device/lib/testing/test_rom/test_rom_core.h.
cc_library(
    name = "test_rom_core",
    srcs = ["//hw/wren/sw:test_rom_core_vexii.c"],
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "@pavona_pavona//hw/top:rv_core_vexii_c_regs",
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/testing/test_rom:test_rom_core_intf",
    ],
)
% endif
