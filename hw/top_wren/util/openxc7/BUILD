# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

package(default_visibility = ["//visibility:public"])

exports_files(["build.sh"])

# What build.sh reads beside itself.
filegroup(
    name = "scripts",
    srcs = glob(["*.py", "*.v", "*.sv"]),
)
