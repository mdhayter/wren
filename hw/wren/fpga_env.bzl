# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Pavona's environments for the boards, with a picture for the OLED in each program.

The picture shows the top, its core and clock, and the program's name. It comes after the 64 KiB of
the flash in the file that is loaded, so a program doesn't get larger. The test ROM puts it on the
OLED (hw/wren/sw/rom_display.c).
"""

load("@pavona_pavona//rules/pavona:defs.bzl", "fpga_genesys2", "fpga_nexysvideo")
load("@pavona_pavona//rules/pavona:exec_env.bzl", "ExecEnvInfo")

# As in hw/wren/sw/rom_display.c.
_PICTURE_ADDRESS = 0x10000

def _with_picture(ctx):
    providers = ctx.super()
    info = [p for p in providers if hasattr(p, "transform")][0]
    add_picture = ctx.attr._add_picture[DefaultInfo].files_to_run
    parent_transform = info.transform
    suffix = "_" + ctx.attr.exec_env
    top, core, mhz = ctx.attr.picture_top, ctx.attr.picture_core, ctx.attr.picture_mhz

    def transform(ctx, exec_env, name, **kwargs):
        fields = parent_transform(ctx, exec_env, name = name, **kwargs)
        if ctx.attr.kind != "flash":
            return fields
        loaded = ctx.actions.declare_file(name + ".with_picture.bin")
        ctx.actions.run(
            outputs = [loaded],
            inputs = [fields["default"]],
            executable = add_picture,
            arguments = [
                "--top=" + top,
                "--core=" + core,
                "--mhz=" + mhz,
                "--name=" + name.removesuffix(suffix),
                "--address={}".format(_PICTURE_ADDRESS),
                fields["default"].path,
                loaded.path,
            ],
            mnemonic = "OledPicture",
        )
        return fields | {"default": loaded}

    fields = {f: getattr(info, f) for f in dir(info)}
    return ExecEnvInfo(**(fields | {"transform": transform}))

_ATTRS = {
    "picture_top": attr.string(mandatory = True, doc = "The top's name"),
    "picture_core": attr.string(mandatory = True, doc = "Its core's name"),
    "picture_mhz": attr.string(mandatory = True, doc = "The core's clock"),
    "_add_picture": attr.label(
        default = "//hw/wren/util/oled:oled_picture",
        executable = True,
        cfg = "exec",
    ),
}

wren_fpga_genesys2 = rule(
    implementation = _with_picture,
    parent = fpga_genesys2,
    attrs = _ATTRS,
)

wren_fpga_nexysvideo = rule(
    implementation = _with_picture,
    parent = fpga_nexysvideo,
    attrs = _ATTRS,
)
