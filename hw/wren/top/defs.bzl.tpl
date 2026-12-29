# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#

load("@pavona_pavona//rules/pavona:hw.bzl", "pavona_top")
load("//hw/top_${top}/data/autogen:defs.bzl", "${top.upper()}_INSTANCES", "${top.upper()}_IPS")

${top.upper()} = pavona_top(
    name = "${top}",
    hjson = str(Label("//hw/top_${top}/data/autogen:top_${top}.gen.hjson")),
    top_lib = str(Label("//hw/top_${top}/sw/autogen:top_${top}")),
    test_pinout = str(Label("//hw/wren/sw:test_pinout")),
% if core != "rv_core_ibex":
    # What the test ROM does for the core.
    test_rom_core = str(Label("//hw/top_${top}/sw:test_rom_core")),
% if core == "rv_core_vexii":
    core_has_pmp = True,
% endif
% endif
    # Execution environments by role, for pavona_test_envs().
    # fpga_test_rom names both boards: a test asking for the role runs on each.
    test_envs = {
        "fpga_test_rom": [
            str(Label("//hw/top_${top}:fpga_genesys2_test_rom")),
            str(Label("//hw/top_${top}:fpga_nexysvideo_test_rom")),
        ],
        # For a test that needs what only one board has.
        "fpga_nexysvideo_test_rom": str(Label("//hw/top_${top}:fpga_nexysvideo_test_rom")),
        "sim_verilator": str(Label("//hw/top_${top}:sim_verilator")),
    },
    # Environments the test ROM is built for.
    test_rom_envs = [
        str(Label("//hw/top_${top}:fpga_genesys2")),
        str(Label("//hw/top_${top}:fpga_nexysvideo")),
        str(Label("//hw/top_${top}:sim_verilator_base")),
    ],
    # Host description, embedded in the host tools (//sw/host/ot_hal).
    host_desc = str(Label("//hw/top_${top}/data:host_desc")),
    top_rtl = str(Label("//hw/top_${top}:rtl_files")),
    # FuseSoC searches the top's directory for its cores.
    top_cores = str(Label("//hw/top_${top}:cores")),
    top_verilator_core = ["lowrisc:dv:top_${top}_chip_verilator_sim"],
    top_verilator_binary = {"binary": ["lowrisc_dv_top_${top}_chip_verilator_sim_0.1/sim-verilator/Vchip_sim_tb"]},
    top_ld = str(Label("//hw/top_${top}/sw/autogen:top_${top}_memory")),
    # 64 KiB of flash: no room for the OTTF's non-volatile scratch and counters.
    ottf_no_nv_storage = True,
    # Bitstream splicing: no OTP, and the ROM takes the unscrambled 32-bit image.
    bitstream_splice = {"otp_size": 0, "rom_field": "rom32"},
    ips = ${top.upper()}_IPS,
    instances = ${top.upper()}_INSTANCES,
    secret_cfgs = {
        "testing": str(Label("//hw/top_${top}/data/autogen:top_${top}.secrets.testing.gen.hjson")),
    },
)
