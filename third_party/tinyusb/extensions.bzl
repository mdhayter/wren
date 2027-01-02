# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Copied (and modified) from Pavona's third_party/freertos/extensions.bzl.

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")

tinyusb = module_extension(
    implementation = lambda _: _tinyusb_repos(),
)

def _tinyusb_repos():
    # TinyUSB (MIT) 0.21.0, for its USB host stack and its EHCI and OHCI drivers, with Mocha's
    # generic-OHCI patch (paths here from the repository's root). Mocha's other OHCI patch, for 64-bit
    # hosts, isn't needed on RV32: the transfer descriptor's pointers are 32 bits already.
    # 0002 is TinyUSB's own fix 73e787ae418d (after 0.21.0): the OHCI driver handed out the same
    # empty TD to two endpoints, so a hub's status transfer took over a keyboard's.
    # 0003 (ours) stops the OHCI driver resetting a root port as soon as a device connects: that
    # enabled every port with a device at address 0, so two full-speed devices on two root ports
    # answered the same SETUP; usbh resets each port after debounce when it enumerates it.
    # 0004 (ours, not yet in TinyUSB) lets hub_open() skip a hub's class descriptor placed between its
    # interface and its status endpoint (TI 0451:1446 does), as Linux does.
    # 0005 (ours, not yet in TinyUSB) resumes an interrupt or bulk endpoint after a transfer error: the
    # controller halts it, and the driver left it so, so a keyboard went silent after one failed poll.
    # 0006 to 0008 (ours, not yet in TinyUSB) make the EHCI driver work with a standard controller, not
    # only ChipIdea's: no write to a register that only ChipIdea has, a frame list of 1024 entries with a
    # correct polling tree, and a wait for the end of a port reset.
    # 0009 is the EHCI part of TinyUSB's own fix 4766660da9c1 (after 0.21.0), as 0003 is for OHCI.
    # 0010 and 0011 (ours; TinyUSB has made the same two fixes itself after 0.21.0) are for several
    # devices at once: the EHCI driver took a transfer that the controller hadn't started for a
    # completed one, and could miss a completion.
    http_archive(
        name = "tinyusb",
        build_file = Label("//third_party/tinyusb:BUILD.tinyusb.bazel"),
        sha256 = "b7cdf35c5ccefb0f61640aff94a732ab4ebcb21498201e4a161545891b23ba01",
        strip_prefix = "tinyusb-0.21.0",
        urls = [
            "https://github.com/hathach/tinyusb/archive/refs/tags/0.21.0.tar.gz",
        ],
        patches = [
            Label("//third_party/tinyusb/patches:0001-ohci-allow-an-OHCI-that-is-not-NXP-s.patch"),
            Label("//third_party/tinyusb/patches:0002-ohci-fix-double-allocation-of-dummy-TDs-in-gtd_find_free.patch"),
            Label("//third_party/tinyusb/patches:0003-ohci-don-t-reset-a-root-port-as-soon-as-a-device-connects.patch"),
            Label("//third_party/tinyusb/patches:0004-hub-skip-class-descriptors-before-the-status-endpoint.patch"),
            Label("//third_party/tinyusb/patches:0005-ohci-resume-an-endpoint-after-a-transfer-error.patch"),
            Label("//third_party/tinyusb/patches:0006-ehci-only-ChipIdea-has-a-TT-control-register.patch"),
            Label("//third_party/tinyusb/patches:0007-ehci-fix-the-periodic-list-of-a-standard-controller.patch"),
            Label("//third_party/tinyusb/patches:0008-ehci-wait-for-the-end-of-a-port-reset.patch"),
            Label("//third_party/tinyusb/patches:0009-ehci-reset-the-root-port-only-after-USBH-debounce.patch"),
            Label("//third_party/tinyusb/patches:0010-ehci-don-t-complete-a-transfer-before-it-has-started.patch"),
            Label("//third_party/tinyusb/patches:0011-ehci-acknowledge-completions-before-looking-for-them.patch"),
        ],
        patch_args = ["-p1"],
    )
