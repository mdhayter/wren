# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Host side of the tests in hw/wren/sw/tests that need one.

load("@rules_rust//rust:defs.bzl", "rust_binary")

package(default_visibility = ["//visibility:public"])

# Pavona's Rust crates. They must be the ones that opentitanlib is built with, and only Pavona's module
# can name them "@crate_index": a module needs crates of its own to use the extension that makes them.
CRATES = "@@rules_rust++crate+crate_index//:"

rust_binary(
    name = "rv_dm_debug_test",
    srcs = ["rv_dm_debug_test.rs"],
    deps = [
        CRATES + "anyhow",
        CRATES + "clap",
        CRATES + "humantime",
        CRATES + "log",
        CRATES + "object",
        "@pavona_pavona//sw/host/opentitanlib",
    ],
)
