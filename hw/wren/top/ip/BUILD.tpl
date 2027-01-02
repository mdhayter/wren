# Copyright lowRISC contributors (OpenTitan project).
# Copyright zeroRISC Inc.
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

package(default_visibility = ["//visibility:public"])

filegroup(
    name = "rtl_files",
    srcs = glob(["**"]) + [
        "//hw/top_${top}/ip/ast:rtl_files",
        "//hw/top_${top}/ip/sensor_ctrl:rtl_files",
        "//hw/top_${top}/ip/xbar_main:rtl_files",
        "//hw/top_${top}/ip/xbar_peri:rtl_files",
        "//hw/top_${top}/ip_autogen/clkmgr:rtl_files",
        "//hw/top_${top}/ip_autogen/flash_ctrl:rtl_files",
        "//hw/top_${top}/ip_autogen/gpio:rtl_files",
        "//hw/top_${top}/ip_autogen/pinmux:rtl_files",
        "//hw/top_${top}/ip_autogen/pwm:rtl_files",
        "//hw/top_${top}/ip_autogen/pwrmgr:rtl_files",
        "//hw/top_${top}/ip_autogen/rstmgr:rtl_files",
% if core == "rv_core_ibex":
        "//hw/top_${top}/ip_autogen/rv_core_ibex:rtl_files",
% endif
        "//hw/top_${top}/ip_autogen/rv_plic:rtl_files",
    ],
)

# Copied and modified from hw/top_egret/ip/BUILD.
filegroup(
    name = "block_descriptions",
    srcs = [
        "//hw/top_${top}/ip/ast/data:ast.hjson",
% if core != "rv_core_ibex":
        "//hw/top_${top}/ip/${core}/data:${core}.hjson",
% endif
        "//hw/top_${top}/ip/sensor_ctrl/data:sensor_ctrl.hjson",
        "//hw/top_${top}/ip/${boards.USB_HOST}/data:${boards.USB_HOST}.hjson",
    ],
)
