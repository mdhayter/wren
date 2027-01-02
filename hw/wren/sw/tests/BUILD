# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0

# Tests of Wren's own blocks, which Pavona's tests don't cover.

load("@pavona_pavona//hw/top:defs.bzl", "pavona_test_envs")
load("@pavona_pavona//rules/pavona:defs.bzl", "fpga_params", "pavona_test", "verilator_params")
load(":defs.bzl", "usb_host_test_envs")

package(default_visibility = ["//visibility:public"])

# usb_ohci with its PHY, and a device directly on any root port for the port reset (board setup in
# the test). FPGA only: Verilator has no PHY, so its PHY side stays in reset.
pavona_test(
    name = "usb_ohci_smoketest",
    srcs = ["usb_ohci_smoketest.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    deps = [
        "//hw/ip/usb_ohci/data:ohci_c_regs",
        "//sw/device/lib/dif:usb_ohci",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:hart",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# usb_ohci's controller against its register description (ohci.hjson): reset values,
# read/write and read-only bits, software reset. Needs no PHY or device, so it runs in Verilator too.
pavona_test(
    name = "usb_ohci_csr_test",
    srcs = ["usb_ohci_csr_test.c"],
    exec_env = usb_host_test_envs(
        [
            "fpga_test_rom",
            "sim_verilator",
        ],
        host = "usb_ohci",
    ),
    deps = [
        "//hw/ip/usb_ohci/data:ohci_c_regs",
        "//sw/device/lib/dif:usb_ohci",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# The reset manager's crash dump with this top's core, after one fault and after a double fault, which
# must stop the core.
pavona_test(
    name = "crash_dump_test",
    srcs = ["crash_dump_test.c"],
    exec_env = pavona_test_envs(
        [
            "fpga_test_rom",
            "sim_verilator",
        ],
        required_ips = [
            "aon_timer",
            "pwrmgr",
            "rstmgr",
        ],
    ),
    verilator = verilator_params(timeout = "long"),
    deps = [
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/dif:aon_timer",
        "@pavona_pavona//sw/device/lib/dif:pwrmgr",
        "@pavona_pavona//sw/device/lib/dif:rstmgr",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing:aon_timer_testutils",
        "@pavona_pavona//sw/device/lib/testing:rstmgr_testutils",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# Normal sleep on this top's core: the clocks stop at the WFI, and the program goes on after the
# wake-up. Pavona's pwrmgr_smoketest covers deep sleep.
pavona_test(
    name = "normal_sleep_test",
    srcs = ["normal_sleep_test.c"],
    exec_env = pavona_test_envs(
        [
            "fpga_test_rom",
            "sim_verilator",
        ],
        required_ips = [
            "aon_timer",
            "pwrmgr",
            "rv_plic",
            "rv_timer",
        ],
    ),
    verilator = verilator_params(timeout = "long"),
    deps = [
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/dif:aon_timer",
        "@pavona_pavona//sw/device/lib/dif:pwrmgr",
        "@pavona_pavona//sw/device/lib/dif:rv_plic",
        "@pavona_pavona//sw/device/lib/dif:rv_timer",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:irq",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing:aon_timer_testutils",
        "@pavona_pavona//sw/device/lib/testing:pwrmgr_testutils",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack on usb_ohci: enumerate a full-speed flash drive (any make) directly on a
# root port (board setup as for usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_enum_test",
    srcs = ["usb_ohci_tinyusb_enum_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ohci",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack on both of usb_ohci's root ports: a device or hub enumerated on each, directly
# or behind a hub (board setup as for usb_ohci_smoketest). Nexys Video only: the Genesys 2's second
# port has no pins.
pavona_test(
    name = "usb_ohci_tinyusb_two_port_test",
    srcs = ["usb_ohci_tinyusb_two_port_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ohci",
    ),
    deps = [
        "//sw/device/lib/dif:usb_ohci",
        "//sw/device/lib/tinyusb:tinyusb_ohci_hub",
        "@pavona_pavona//hw/top/dt:usb_ohci",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack and hub driver on usb_ohci: a hub on a root port with a full-speed flash
# drive and a low-speed HID device (a keyboard) behind it (board setup as for usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_hub_test",
    srcs = ["usb_ohci_tinyusb_hub_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ohci_hub",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's mass storage class driver on usb_ohci: read a flash drive's first block and check its
# partition table, the drive directly on a root port or behind a hub there (board setup as for
# usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_msc_test",
    srcs = ["usb_ohci_tinyusb_msc_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ohci_hub_msc",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# How fast a flash drive on usb_ohci is read, in commands of 512 bytes to 8 KiB: it prints the speeds,
# and checks only the data (board setup as for usb_ohci_smoketest). util/test-nexysvideo.sh -m runs
# it.
pavona_test(
    name = "usb_ohci_tinyusb_msc_speed_test",
    srcs = ["usb_ohci_tinyusb_msc_speed_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ohci_hub_msc",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:crc32",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:math",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's HID class driver on usb_ohci: a boot keyboard directly on a root port or behind a hub
# there, its LEDs flashed by SET_REPORT (board setup as for usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_hid_test",
    srcs = ["usb_ohci_tinyusb_hid_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ohci_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# Manual: echo what is typed on a keyboard on usb_ohci (directly on a root port or behind a hub
# there) to the UART until Enter (board setup as for usb_ohci_smoketest). Someone has to type
# within two minutes.
pavona_test(
    name = "usb_ohci_tinyusb_keyboard_echo_test",
    srcs = ["usb_ohci_tinyusb_keyboard_echo_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    fpga = fpga_params(
        timeout = "long",
        tags = ["manual"],
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ohci_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# Manual: a digikbd (a small device that types known text when asked with the keyboard LEDs,
# https://github.com/mdhayter/digikbd) on usb_ohci, directly on a root port or behind a hub there:
# ask for each of its responses and check the text (board setup as for usb_ohci_smoketest).
pavona_test(
    name = "usb_ohci_tinyusb_keyboard_emu_test",
    srcs = ["usb_ohci_tinyusb_keyboard_emu_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_test_rom"],
        host = "usb_ohci",
    ),
    fpga = fpga_params(
        timeout = "moderate",
        tags = ["manual"],
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ohci_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# usb_ehci with its PHY, and a device directly on any root port for the port reset (board setup in
# the test). Nexys Video only: Verilator has no PHY, and the Genesys 2's port has no pins yet.
pavona_test(
    name = "usb_ehci_smoketest",
    srcs = ["usb_ehci_smoketest.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/dif:usb_ehci",
        "@pavona_pavona//hw/top:usb_ehci_c_regs",
        "@pavona_pavona//hw/top/dt:usb_ehci",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:hart",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# usb_ehci's registers (reset values, read/write and read-only bits, software reset), its schedules
# from SRAM and a DMA error. Needs no device, so it runs in Verilator too.
pavona_test(
    name = "usb_ehci_csr_test",
    srcs = ["usb_ehci_csr_test.c"],
    exec_env = usb_host_test_envs(
        [
            "fpga_test_rom",
            "sim_verilator",
        ],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/dif:usb_ehci",
        "@pavona_pavona//hw/top:usb_ehci_c_regs",
        "@pavona_pavona//hw/top/dt:usb_ehci",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack started on usb_ehci, without a device: in Verilator too.
pavona_test(
    name = "usb_ehci_tinyusb_init_test",
    srcs = ["usb_ehci_tinyusb_init_test.c"],
    exec_env = usb_host_test_envs(
        [
            "fpga_nexysvideo_test_rom",
            "sim_verilator",
        ],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/dif:usb_ehci",
        "//sw/device/lib/tinyusb:tinyusb_ehci",
        "@pavona_pavona//hw/top:usb_ehci_c_regs",
        "@pavona_pavona//hw/top/dt:usb_ehci",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack on usb_ehci: enumerate a full-speed flash drive (any make) directly on a
# root port (board setup as for usb_ehci_smoketest).
pavona_test(
    name = "usb_ehci_tinyusb_enum_test",
    srcs = ["usb_ehci_tinyusb_enum_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ehci",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's host stack and hub driver on usb_ehci: a hub on a root port with a full-speed flash
# drive and a low-speed HID device (a keyboard) behind it (board setup as for usb_ehci_smoketest).
pavona_test(
    name = "usb_ehci_tinyusb_hub_test",
    srcs = ["usb_ehci_tinyusb_hub_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ehci_hub",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's mass storage class driver on usb_ehci: read a flash drive's first block and check its
# partition table, the drive directly on a root port or behind a hub there (board setup as for
# usb_ehci_smoketest).
pavona_test(
    name = "usb_ehci_tinyusb_msc_test",
    srcs = ["usb_ehci_tinyusb_msc_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ehci_hub_msc",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# How fast a flash drive on usb_ehci is read, in commands of 512 bytes to 8 KiB: it prints the speeds,
# and checks only the data (board setup as for usb_ehci_smoketest). util/test-nexysvideo.sh -m runs
# it.
pavona_test(
    name = "usb_ehci_tinyusb_msc_speed_test",
    srcs = ["usb_ehci_tinyusb_msc_speed_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ehci_hub_msc",
        "@pavona_pavona//hw/top:usb_ehci_c_regs",
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:bitfield",
        "@pavona_pavona//sw/device/lib/base:crc32",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:math",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# TinyUSB's HID class driver on usb_ehci: a boot keyboard directly on a root port or behind a hub
# there, its LEDs flashed by SET_REPORT (board setup as for usb_ehci_smoketest).
pavona_test(
    name = "usb_ehci_tinyusb_hid_test",
    srcs = ["usb_ehci_tinyusb_hid_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ehci_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# Manual: echo what is typed on a keyboard on usb_ehci (directly on a root port or behind a hub
# there) to the UART until Enter (board setup as for usb_ehci_smoketest). Someone has to type
# within two minutes.
pavona_test(
    name = "usb_ehci_tinyusb_keyboard_echo_test",
    srcs = ["usb_ehci_tinyusb_keyboard_echo_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    fpga = fpga_params(
        timeout = "long",
        tags = ["manual"],
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ehci_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# Manual: a digikbd (a small device that types known text when asked with the keyboard LEDs,
# https://github.com/mdhayter/digikbd) on usb_ehci, directly on a root port or behind a hub there:
# ask for each of its responses and check the text (board setup as for usb_ehci_smoketest).
pavona_test(
    name = "usb_ehci_tinyusb_keyboard_emu_test",
    srcs = ["usb_ehci_tinyusb_keyboard_emu_test.c"],
    exec_env = usb_host_test_envs(
        ["fpga_nexysvideo_test_rom"],
        host = "usb_ehci",
    ),
    fpga = fpga_params(
        timeout = "moderate",
        tags = ["manual"],
    ),
    deps = [
        "//sw/device/lib/tinyusb:tinyusb_ehci_hub_hid",
        "@pavona_pavona//sw/device/lib/runtime:ibex",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# A debugger on rv_dm: breakpoints, registers, memory, single steps, halts at any time, reset. Needs
# a JTAG adapter on rv_dm's pads (README.md, "JTAG debug through rv_dm").
pavona_test(
    name = "rv_dm_debug_test",
    srcs = ["rv_dm_debug_test.c"],
    exec_env = pavona_test_envs(
        ["fpga_test_rom"],
        required_ips = ["rv_dm"],
    ),
    fpga = fpga_params(
        needs_jtag = True,
        test_cmd = """
            --bootstrap="{firmware}"
            --firmware-elf="{firmware:elf}"
        """,
        test_harness = "//hw/wren/sw/host:rv_dm_debug_test",
    ),
    deps = [
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# A wren, the core and its clock on the board's OLED, through spi_host1. It checks the bytes on the
# data pad; whether the picture is right, only someone at the board can see.
pavona_test(
    name = "oled_test",
    srcs = ["oled_test.c"],
    exec_env = pavona_test_envs(
        ["fpga_test_rom"],
        required_ips = [
            "gpio",
            "pinmux",
            "rv_timer",
            "spi_host",
        ],
    ),
    deps = [
        "//hw/wren/sw/lib:core_clock",
        "//hw/wren/sw/lib:oled",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# Manual: runs until the next reset, after it has said PASS. The wren hops to and fro on the OLED, with
# the time since the start, and the temperature if there is a PmodHYGRO.
pavona_test(
    name = "oled_demo",
    srcs = ["oled_demo.c"],
    exec_env = pavona_test_envs(
        ["fpga_test_rom"],
        required_ips = [
            "gpio",
            "i2c",
            "pinmux",
            "rv_timer",
            "spi_host",
        ],
    ),
    fpga = fpga_params(tags = ["manual"]),
    deps = [
        "//hw/wren/sw/lib:core_clock",
        "//hw/wren/sw/lib:hdc1080",
        "//hw/wren/sw/lib:oled",
        "@pavona_pavona//hw/top/dt",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/dif:gpio",
        "@pavona_pavona//sw/device/lib/dif:pinmux",
        "@pavona_pavona//sw/device/lib/runtime:hart",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/runtime:print",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)

# What limits the core: small kernels for the core alone, SRAM, flash and peripherals. It prints
# cycles, and checks only the kernels' results. util/test-nexysvideo.sh -m runs it at -O3.
pavona_test(
    name = "perf_test",
    srcs = ["perf_test.c"],
    exec_env = pavona_test_envs([
        "fpga_test_rom",
        "sim_verilator",
    ]),
    deps = [
        "@pavona_pavona//hw/top:rv_timer_c_regs",
        "@pavona_pavona//hw/top/dt:rv_timer",
        "@pavona_pavona//sw/device/lib/arch:device",
        "@pavona_pavona//sw/device/lib/base:csr",
        "@pavona_pavona//sw/device/lib/base:macros",
        "@pavona_pavona//sw/device/lib/base:mmio",
        "@pavona_pavona//sw/device/lib/runtime:log",
        "@pavona_pavona//sw/device/lib/testing/test_framework:check",
        "@pavona_pavona//sw/device/lib/testing/test_framework:ottf_main",
    ],
)
