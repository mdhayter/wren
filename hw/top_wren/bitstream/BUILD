# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Copied (and modified) from hw/top_scafi_deprecated/bitstream/BUILD.

load("@rules_pkg//pkg:tar.bzl", "pkg_tar")
load("@pavona_pavona//rules:fusesoc.bzl", "fusesoc_build")
load("@pavona_pavona//rules:bitstreams.bzl", "bitstream_manifest_fragment")
load("@pavona_pavona//rules/pavona:splice.bzl", "bitstream_splice")
load("//hw/top_wren/util/openxc7:defs.bzl", "openxc7_bitstream")

package(default_visibility = ["//visibility:public"])

_FPGA_PATH_TMPL = "lowrisc_systems_{}_0.1/synth-vivado/{}"

fusesoc_build(
    name = "fpga_genesys2",
    testonly = True,
    srcs = [
        "@pavona_pavona//hw:rtl_files",
        "//hw/top_wren:rtl_files",
    ],
    cores = [
        "@pavona_pavona//hw:cores",
        "//hw/top_wren:cores",
    ],
    output_groups = {
        "bitstream": [_FPGA_PATH_TMPL.format("chip_wren_genesys2", "lowrisc_systems_chip_wren_genesys2_0.1.bit")],
        "mmi": [_FPGA_PATH_TMPL.format("chip_wren_genesys2", "memories.mmi")],
        "logs": [_FPGA_PATH_TMPL.format("chip_wren_genesys2", "lowrisc_systems_chip_wren_genesys2_0.1.runs/")],
    },
    systems = ["lowrisc:systems:chip_wren_genesys2:0.1"],
    tags = ["manual"],
    target = "synth",
)

# The Nexys Video build: as the Genesys 2's, without the manifest and archive.
fusesoc_build(
    name = "fpga_nexysvideo",
    testonly = True,
    srcs = [
        "@pavona_pavona//hw:rtl_files",
        "//hw/top_wren:rtl_files",
    ],
    cores = [
        "@pavona_pavona//hw:cores",
        "//hw/top_wren:cores",
    ],
    output_groups = {
        "bitstream": [_FPGA_PATH_TMPL.format("chip_wren_nexysvideo", "lowrisc_systems_chip_wren_nexysvideo_0.1.bit")],
        "mmi": [_FPGA_PATH_TMPL.format("chip_wren_nexysvideo", "memories.mmi")],
        "logs": [_FPGA_PATH_TMPL.format("chip_wren_nexysvideo", "lowrisc_systems_chip_wren_nexysvideo_0.1.runs/")],
    },
    systems = ["lowrisc:systems:chip_wren_nexysvideo:0.1"],
    tags = ["manual"],
    target = "synth",
)

filegroup(
    name = "genesys2_bitstream",
    testonly = True,
    srcs = [":fpga_genesys2"],
    output_group = "bitstream",
    tags = ["manual"],
)

filegroup(
    name = "genesys2_mmi",
    testonly = True,
    srcs = [":fpga_genesys2"],
    output_group = "mmi",
    tags = ["manual"],
)

bitstream_manifest_fragment(
    name = "wren_genesys2_manifest",
    testonly = True,
    srcs = [":fpga_genesys2"],
    bitstream = "bitstream",
    design = "chip_wren_genesys2",
    memories = [
        "rom",
    ],
    memory_map_file = ":genesys2_mmi",
    tags = ["manual"],
)

pkg_tar(
    name = "wren_genesys2_archive",
    testonly = True,
    srcs = [":wren_genesys2_manifest"],
    mode = "0444",
    package_dir = "build-bin/hw/top_wren/chip_wren_genesys2",
    strip_prefix = "/hw/top_wren/bitstream/wren_genesys2_manifest",
    tags = ["manual"],
)

# The bitstream with the test ROM spliced in, for loading by hand (tests in
# //hw/top_wren:fpga_genesys2_test_rom load their own splice).
bitstream_splice(
    name = "fpga_genesys2_test_rom",
    testonly = True,
    exec_env = "//hw/top_wren:fpga_genesys2_test_rom",
    tags = ["manual"],
)

filegroup(
    name = "nexysvideo_bitstream",
    testonly = True,
    srcs = [":fpga_nexysvideo"],
    output_group = "bitstream",
    tags = ["manual"],
)

filegroup(
    name = "nexysvideo_mmi",
    testonly = True,
    srcs = [":fpga_nexysvideo"],
    output_group = "mmi",
    tags = ["manual"],
)

# The bitstream with the test ROM spliced in, for loading by hand.
bitstream_splice(
    name = "fpga_nexysvideo_test_rom",
    testonly = True,
    exec_env = "//hw/top_wren:fpga_nexysvideo_test_rom",
    tags = ["manual"],
)

# The Nexys Video bitstream from the open-source flow (openXC7), the test ROM built in: no MMI, no
# splice. Tests use it with --//hw/top_wren:nexysvideo_flow=openxc7 (//hw/top_wren:BUILD). Needs
# OPENXC7_ROOT and OSS_CAD_SUITE_ROOT (--repo_env); see hw/top_wren/util/openxc7/README.md.
filegroup(
    name = "test_rom_nexysvideo_rom32",
    testonly = True,
    srcs = ["@pavona_pavona//sw/device/lib/testing/test_rom"],
    output_group = "fpga_nexysvideo_rom32",
    tags = ["manual"],
)

openxc7_bitstream(
    name = "fpga_nexysvideo_openxc7",
    testonly = True,
    srcs = [
        "@pavona_pavona//hw:rtl_files",
        "//hw/top_wren:rtl_files",
    ],
    cores = [
        "@pavona_pavona//hw:cores",
        "//hw/top_wren:cores",
    ],
    rom = ":test_rom_nexysvideo_rom32",
    system = "lowrisc:systems:chip_wren_nexysvideo:0.1",
    tags = ["manual"],
    xdcs = [
        "//hw/top_wren/data:pins_nexysvideo.xdc",
        "//hw/top_wren/data:clocks.xdc",
    ],
)
