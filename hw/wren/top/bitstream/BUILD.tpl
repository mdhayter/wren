# Copyright lowRISC contributors (OpenTitan project).
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Copied (and modified) from hw/top_scafi_deprecated/bitstream/BUILD.

load("@rules_pkg//pkg:tar.bzl", "pkg_tar")
load("@pavona_pavona//rules:fusesoc.bzl", "fusesoc_build")
load("@pavona_pavona//rules:bitstreams.bzl", "bitstream_manifest_fragment")
load("@pavona_pavona//rules/pavona:splice.bzl", "bitstream_splice")

package(default_visibility = ["//visibility:public"])

_FPGA_PATH_TMPL = "lowrisc_systems_{}_0.1/synth-vivado/{}"

fusesoc_build(
    name = "fpga_genesys2",
    testonly = True,
    srcs = [
        "@pavona_pavona//hw:rtl_files",
        "//hw/top_${top}:rtl_files",
    ],
    cores = [
        "@pavona_pavona//hw:cores",
        "//hw/top_${top}:cores",
    ],
    output_groups = {
        "bitstream": [_FPGA_PATH_TMPL.format("chip_${top}_genesys2", "lowrisc_systems_chip_${top}_genesys2_0.1.bit")],
        "mmi": [_FPGA_PATH_TMPL.format("chip_${top}_genesys2", "memories.mmi")],
        "logs": [_FPGA_PATH_TMPL.format("chip_${top}_genesys2", "lowrisc_systems_chip_${top}_genesys2_0.1.runs/")],
    },
    systems = ["lowrisc:systems:chip_${top}_genesys2:0.1"],
    tags = ["manual"],
    target = "synth",
)

# The Nexys Video build: as the Genesys 2's, without the manifest and archive.
fusesoc_build(
    name = "fpga_nexysvideo",
    testonly = True,
    srcs = [
        "@pavona_pavona//hw:rtl_files",
        "//hw/top_${top}:rtl_files",
    ],
    cores = [
        "@pavona_pavona//hw:cores",
        "//hw/top_${top}:cores",
    ],
    output_groups = {
        "bitstream": [_FPGA_PATH_TMPL.format("chip_${top}_nexysvideo", "lowrisc_systems_chip_${top}_nexysvideo_0.1.bit")],
        "mmi": [_FPGA_PATH_TMPL.format("chip_${top}_nexysvideo", "memories.mmi")],
        "logs": [_FPGA_PATH_TMPL.format("chip_${top}_nexysvideo", "lowrisc_systems_chip_${top}_nexysvideo_0.1.runs/")],
    },
    systems = ["lowrisc:systems:chip_${top}_nexysvideo:0.1"],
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
    name = "${top}_genesys2_manifest",
    testonly = True,
    srcs = [":fpga_genesys2"],
    bitstream = "bitstream",
    design = "chip_${top}_genesys2",
    memories = [
        "rom",
    ],
    memory_map_file = ":genesys2_mmi",
    tags = ["manual"],
)

pkg_tar(
    name = "${top}_genesys2_archive",
    testonly = True,
    srcs = [":${top}_genesys2_manifest"],
    mode = "0444",
    package_dir = "build-bin/hw/top_${top}/chip_${top}_genesys2",
    strip_prefix = "/hw/top_${top}/bitstream/${top}_genesys2_manifest",
    tags = ["manual"],
)

# The bitstream with the test ROM spliced in, for loading by hand (tests in
# //hw/top_${top}:fpga_genesys2_test_rom load their own splice).
bitstream_splice(
    name = "fpga_genesys2_test_rom",
    testonly = True,
    exec_env = "//hw/top_${top}:fpga_genesys2_test_rom",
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
    exec_env = "//hw/top_${top}:fpga_nexysvideo_test_rom",
    tags = ["manual"],
)
