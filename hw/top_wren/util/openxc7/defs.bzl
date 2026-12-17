# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

"""A bitstream built with the open-source flow (openXC7), the test ROM built in. See README.md."""

load("@openxc7_env//:env.bzl", "OPENXC7_ENV")

def _corefiles2rootarg(core):
    return core.dirname

def _openxc7_bitstream_impl(ctx):
    for var, value in OPENXC7_ENV.items():
        if not value:
            fail("{} is not set: give it with --repo_env (see hw/top_wren/util/openxc7/README.md)".format(var))
    out = ctx.label.name
    bit = ctx.actions.declare_file("{}/wren.bit".format(out))
    report = ctx.actions.declare_file("{}/report.json".format(out))
    fmax = ctx.actions.declare_file("{}/fmax.txt".format(out))
    logs = ctx.actions.declare_directory("{}/logs".format(out))

    # As fusesoc_build: FuseSoC's cache outside the sandbox (lowrisc/opentitan#27346).
    cfg = ctx.actions.declare_file("{}.fusesoc_config.toml".format(out))
    ctx.actions.write(cfg, "[main]\n  cache_root = /tmp/fusesoc-cache\n")
    roots = ctx.actions.declare_file("{}.cores_roots.txt".format(out))
    ctx.actions.write(roots, "\n".join(sorted({_corefiles2rootarg(c): None for c in ctx.files.cores}.keys())) + "\n")

    args = ctx.actions.args()
    args.add(bit.dirname)
    args.add(ctx.file.rom)
    args.add(ctx.executable._fusesoc)
    args.add(cfg)
    args.add(roots)
    args.add(ctx.attr.system)
    args.add_all(ctx.files.xdcs)
    ctx.actions.run(
        mnemonic = "OpenXC7",
        progress_message = "Building %{label} with openXC7 (about 30 min)",
        executable = ctx.executable._build,
        arguments = [args],
        inputs = ctx.files.srcs + ctx.files.cores + ctx.files.xdcs + ctx.files._scripts + [ctx.file.rom, cfg, roots],
        tools = [ctx.executable._fusesoc],
        outputs = [bit, report, fmax, logs],
        use_default_shell_env = False,
        env = OPENXC7_ENV | {
            "HOME": "{}/homeless-shelter".format(bit.dirname),
            "PATH": "/bin:/usr/bin:/usr/local/bin",
        },
    )
    return [
        DefaultInfo(files = depset([bit])),
        OutputGroupInfo(
            bitstream = depset([bit]),
            report = depset([report, fmax]),
            logs = depset([logs]),
        ),
    ]

openxc7_bitstream = rule(
    implementation = _openxc7_bitstream_impl,
    attrs = {
        "srcs": attr.label_list(allow_files = True, doc = "RTL and core files FuseSoC reads"),
        "cores": attr.label_list(allow_files = True, doc = "Core files: their directories are FuseSoC's cores roots"),
        "system": attr.string(mandatory = True, doc = "The chip's FuseSoC VLNV"),
        "rom": attr.label(allow_single_file = True, mandatory = True, doc = "The ROM image to build in, a 32-bit .vmem"),
        "xdcs": attr.label_list(allow_files = [".xdc"], doc = "Constraints; nextpnr skips what it can't use"),
        "_build": attr.label(default = ":build.sh", executable = True, allow_single_file = True, cfg = "exec"),
        "_scripts": attr.label(default = ":scripts"),
        "_fusesoc": attr.label(default = "@pavona_pavona//util:fusesoc_build", executable = True, cfg = "exec"),
    },
)
