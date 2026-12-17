# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

"""Where the openXC7 flow's tools are, from the environment (`--repo_env`), as for Vivado.

OPENXC7_ROOT: nextpnr-xilinx, fasm2frames, xc7frames2bit and prjxray-db (nextpnr with BUFHCE
region constraints, openXC7/nextpnr-xilinx e60e8b84 or later). OSS_CAD_SUITE_ROOT: Yosys with the
slang plugin. Unset, the openXC7 bitstream rule fails with a message instead of using PATH.
"""

OPENXC7_ENV_VARS = ["OPENXC7_ROOT", "OSS_CAD_SUITE_ROOT"]

def _openxc7_env_repo_impl(rctx):
    entries = "\n".join(["    \"{}\": \"{}\",".format(v, rctx.getenv(v, "")) for v in OPENXC7_ENV_VARS])
    rctx.file("env.bzl", "OPENXC7_ENV = {{\n{}\n}}\n".format(entries))
    rctx.file("BUILD.bazel", "exports_files(glob([\"**\"]))\n")

openxc7_env_repo = repository_rule(
    implementation = _openxc7_env_repo_impl,
    environ = OPENXC7_ENV_VARS,
)
