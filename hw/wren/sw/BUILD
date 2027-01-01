# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

load("@bazel_skylib//rules:common_settings.bzl", "bool_flag")
load("@pavona_pavona//rules/pavona:defs.bzl", "PAVONA_CPU")

package(default_visibility = ["//visibility:public"])

filegroup(
    name = "all_files",
    srcs = glob(["**"]),
)

# The opentitantool configurations of Wren on each board (the pins of its reset
# and straps), for the board's built-in interface (ftdi_genesys2, ftdi_nexysvideo).
exports_files([
    "ftdi_genesys2.json5",
    "ftdi_genesys2_tusb1210.json5",
    "ftdi_nexysvideo.json5",
    # Built in the top's own sw/BUILD, for a top with this core.
    "test_rom_core_kudu.c",
    "test_rom_core_vexii.c",
])

# usbdev's PHY has a differential receiver: the TUSB1210 (RX_RCV) does, the
# Dual USB PMOD doesn't. Set it for test runs on the TUSB1210 only
# (--//hw/wren/sw:usbdev_diff_rcvr): the usbdev tests then also run with the
# receiver on, which fails on the Pmod.
bool_flag(
    name = "usbdev_diff_rcvr",
    build_setting_default = False,
)

config_setting(
    name = "usbdev_diff_rcvr_on",
    flag_values = {":usbdev_diff_rcvr": "True"},
)

# Which pads test software uses: see sw/device/lib/testing/test_pinout.h.
cc_library(
    name = "test_pinout",
    srcs = ["test_pinout.c"],
    local_defines = select({
        ":usbdev_diff_rcvr_on": ["WREN_USBDEV_DIFF_RCVR=1"],
        "//conditions:default": ["WREN_USBDEV_DIFF_RCVR=0"],
    }),
    target_compatible_with = [PAVONA_CPU],
    deps = [
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/dif:pinmux",
        "@pavona_pavona//sw/device/lib/testing:test_pinout_intf",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
    ],
)

# Only for spi_device.h: the library itself needs an lc_ctrl.
cc_library(
    name = "rom_driver_headers",
    textual_hdrs = ["@pavona_pavona//sw/device/silicon_creator/lib/drivers:no_otp_test_rom_driver_srcs"],
)

# For the test ROM: puts the picture that is loaded with a program on the OLED.
cc_library(
    name = "rom_display",
    srcs = ["rom_display.c"],
    linkopts = ["-Wl,--wrap=spi_device_cmd_get"],
    local_defines = ["HAS_FLASH_CTRL"],  # for spi_device.h
    target_compatible_with = [PAVONA_CPU],
    deps = [
        ":rom_driver_headers",
        "@pavona_pavona//hw/top:flash_ctrl_c_regs",
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/dif:gpio",
        "@pavona_pavona//sw/device/lib/dif:pinmux",
        "@pavona_pavona//sw/device/lib/dif:spi_host",
        "@pavona_pavona//sw/device/lib/runtime:hart",
        "@pavona_pavona//sw/device/silicon_creator/lib:error",
    ],
    alwayslink = True,
)
