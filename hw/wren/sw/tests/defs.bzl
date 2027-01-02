# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

"""Execution environments for the USB host's tests."""

load("@pavona_pavona//hw/top:defs.bzl", "ALL_IP_NAMES", "pavona_test_envs")

def usb_host_test_envs(roles, host):
    """pavona_test_envs() for a test of one of the USB host's controllers.

    The tops have one of them (USB_HOST in util/wren_boards.py), and pavona_test_envs() fails for a
    block that is in no top. Here a test of the other one gets no environments.

    Args:
      roles: as for pavona_test_envs().
      host: the controller, "usb_ehci" or "usb_ohci".

    Returns:
      The `exec_env` dictionary.
    """
    if host not in ALL_IP_NAMES:
        return {}
    return pavona_test_envs(roles, required_ips = [host])
