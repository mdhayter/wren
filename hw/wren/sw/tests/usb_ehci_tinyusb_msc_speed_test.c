// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Measures how fast a USB flash drive on usb_ehci is read, with TinyUSB's host
// stack and mass storage class driver: sequential READ(10) commands of a few
// sizes, each size in several passes over the same blocks from block 0. It only
// reads, so the drive's contents don't matter and don't change.
//
// One transfer is in flight at a time, as the class driver works, so small
// commands show the software's and the drive's time per command, and large ones
// the controller's. The largest is two pages, as much as one transfer
// descriptor of an OHCI controller holds.
//
// It measures with two of EHCI's interrupt thresholds, which also delay what
// polling software sees: the 1 ms that tusb_pavona_ehci.c sets (the reset
// value), as an OHCI controller's once a frame, and 125 us.
//
// Before the timed passes an untimed one for each size takes the CRC32 of what
// it reads: all must agree. The test fails on that, on an error or on a
// timeout, not on a speed. For each pass it prints the speed in kB/s (1000
// bytes) and how many times the software polled: the more, the more time the
// core had to spare.
//
// Each drive that is mounted a few seconds after the first is measured, one
// after the other: directly on a root port or behind a hub there, which may
// cost some speed. Board setup as for usb_ehci_smoketest.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/usb_ehci.h"
#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/bitfield.h"
#include "sw/device/lib/base/crc32.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/math.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/runtime/ibex.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"
#include "tusb.h"

#include "hw/top/usb_ehci_regs.h"  // Generated.

OTTF_DEFINE_TEST_CONFIG();

// Long enough for a hub and the drive behind it to be enumerated, and for the
// drive to become ready.
static const uint32_t kMountUsec = 15 * 1000 * 1000;
// From the first drive's mount to the first read: for other devices, so that
// their enumeration doesn't fall into a measurement.
static const uint32_t kSettleUsec = 4 * 1000 * 1000;
// The time for one command, in which a drive may pause.
static const uint32_t kReadUsec = 2 * 1000 * 1000;

enum {
  kBlockSize = 512,
  kLun = 0,
  kMaxBlocks = 16,
  kPasses = 3,
  // What the CRC passes read: a multiple of every command's size.
  kCheckBlocks = 512,
};

typedef struct speed_case {
  // Blocks for each command, and for each timed pass.
  uint16_t command_blocks;
  uint32_t pass_blocks;
} speed_case_t;

static const speed_case_t kCases[] = {
    {.command_blocks = 1, .pass_blocks = 512},
    {.command_blocks = 8, .pass_blocks = 2048},
    {.command_blocks = kMaxBlocks, .pass_blocks = 2048},
};

// EHCI's interrupt thresholds to measure with, in microframes of 125 us: the
// controller reports completed transfers at the end of that many. 8 is the
// reset value and what tusb_pavona_ehci.c sets, and so what other programs
// have.
static const uint32_t kThresholds[] = {8, 1};

// The time in which the controller must halt: EHCI gives it 16 microframes.
static const uint32_t kHaltUsec = 2000;

// The controller writes it by DMA (main SRAM). On a page boundary, so that the
// largest command is two pages.
static uint8_t buffer[kMaxBlocks * kBlockSize] __attribute__((aligned(4096)));

// The drives' addresses, in the order they were mounted.
static uint8_t drives[CFG_TUH_DEVICE_MAX];
static volatile size_t num_drives;
static volatile bool read_done;
static volatile bool read_ok;

void tuh_msc_mount_cb(uint8_t daddr) {
  if (num_drives < ARRAYSIZE(drives)) {
    drives[num_drives++] = daddr;
  }
}

void tuh_msc_umount_cb(uint8_t daddr) {
  CHECK(false, "drive at address %d unmounted", daddr);
}

static bool read_complete(uint8_t daddr,
                          const tuh_msc_complete_data_t *cb_data) {
  (void)daddr;
  read_ok = cb_data->csw->status == MSC_CSW_STATUS_PASSED &&
            cb_data->csw->data_residue == 0;
  read_done = true;
  return true;
}

// Polled: services the controller, then lets the stack run.
static void poll(void) {
  tuh_int_handler(BOARD_TUH_RHPORT, false);
  tuh_task();
}

// Reads `count` blocks of the drive at `daddr`, from block `lba`, into
// `buffer`. Returns how many times it polled.
static uint32_t read_blocks(uint8_t daddr, uint32_t lba, uint16_t count) {
  uint32_t polls = 0;
  read_done = false;
  ibex_timeout_t timeout = ibex_timeout_init(kReadUsec);
  CHECK(tuh_msc_read10(daddr, kLun, buffer, lba, count, read_complete, 0),
        "READ(10) of block %u refused", lba);
  while (!read_done) {
    poll();
    ++polls;
    CHECK(!ibex_timeout_check(&timeout), "timed out reading block %u", lba);
  }
  CHECK(read_ok, "reading %u blocks from %u failed", count, lba);
  return polls;
}

static uint32_t check_pass(uint8_t daddr, uint16_t command_blocks) {
  uint32_t crc;
  crc32_init(&crc);
  for (uint32_t lba = 0; lba < kCheckBlocks; lba += command_blocks) {
    // A command that brings nothing must not pass for the data of the last one.
    for (size_t i = 0; i < command_blocks; ++i) {
      buffer[i * kBlockSize] = (uint8_t)~buffer[i * kBlockSize];
    }
    read_blocks(daddr, lba, command_blocks);
    crc32_add(&crc, buffer, command_blocks * kBlockSize);
  }
  return crc32_finish(&crc);
}

// Sets the interrupt threshold, which EHCI allows only while the controller is
// halted. That is for less time than the 3 ms after which a device suspends.
static void set_threshold(uint32_t microframes) {
  mmio_region_t ehci =
      mmio_region_from_addr(dt_usb_ehci_primary_reg_block(kDtUsbEhciFirst));
  uint32_t command = mmio_region_read32(ehci, USB_EHCI_USBCMD_REG_OFFSET);
  mmio_region_write32(
      ehci, USB_EHCI_USBCMD_REG_OFFSET,
      bitfield_bit32_write(command, USB_EHCI_USBCMD_RS_BIT, false));
  ibex_timeout_t timeout = ibex_timeout_init(kHaltUsec);
  while (
      !bitfield_bit32_read(mmio_region_read32(ehci, USB_EHCI_USBSTS_REG_OFFSET),
                           USB_EHCI_USBSTS_HCHALTED_BIT)) {
    CHECK(!ibex_timeout_check(&timeout), "the controller doesn't halt");
  }
  command =
      bitfield_field32_write(command, USB_EHCI_USBCMD_ITC_FIELD, microframes);
  mmio_region_write32(ehci, USB_EHCI_USBCMD_REG_OFFSET, command);
  CHECK(mmio_region_read32(ehci, USB_EHCI_USBCMD_REG_OFFSET) == command,
        "the interrupt threshold wasn't set");
}

static void timed_pass(uint8_t daddr, const speed_case_t *speed_case,
                       size_t pass) {
  uint32_t polls = 0;
  uint64_t start = ibex_mcycle_read();
  for (uint32_t lba = 0; lba < speed_case->pass_blocks;
       lba += speed_case->command_blocks) {
    polls += read_blocks(daddr, lba, speed_case->command_blocks);
  }
  uint64_t cycles = ibex_mcycle_read() - start;
  uint32_t usec =
      (uint32_t)udiv64_slow(cycles * 1000, kClockFreqCpuHz / 1000, NULL);
  uint32_t bytes = speed_case->pass_blocks * kBlockSize;
  // At most 1 MiB a pass, so this fits in 32 bits.
  LOG_INFO(
      "SPEED %u bytes/command, pass %u: %u kB/s (%u bytes, %u us, %u "
      "polls)",
      speed_case->command_blocks * kBlockSize, pass, bytes * 1000 / usec, bytes,
      usec, polls);
}

static void measure(uint8_t daddr) {
  tuh_bus_info_t bus;
  CHECK(tuh_bus_info_get(daddr, &bus), "no bus information");
  uint16_t vid, pid;
  CHECK(tuh_vid_pid_get(daddr, &vid, &pid), "no device descriptor");
  uint32_t block_count = tuh_msc_get_block_count(daddr, kLun);
  uint32_t block_size = tuh_msc_get_block_size(daddr, kLun);
  LOG_INFO("DRIVE %04x:%04x %s: %u blocks of %u bytes", vid, pid,
           bus.hub_addr == 0 ? "on a root port" : "behind a hub", block_count,
           block_size);
  CHECK(block_size == kBlockSize, "block size %u, expected %u", block_size,
        kBlockSize);

  uint32_t crc = 0;
  for (size_t i = 0; i < ARRAYSIZE(kCases); ++i) {
    CHECK(block_count >= kCases[i].pass_blocks, "the drive is too small");
    uint32_t this_crc = check_pass(daddr, kCases[i].command_blocks);
    CHECK(i == 0 || this_crc == crc,
          "CRC 0x%08x with %u bytes/command, 0x%08x before", this_crc,
          kCases[i].command_blocks * kBlockSize, crc);
    crc = this_crc;
  }
  LOG_INFO("CRC32 of the first %u bytes: 0x%08x with every command size",
           kCheckBlocks * kBlockSize, crc);

  for (size_t i = 0; i < ARRAYSIZE(kCases); ++i) {
    for (size_t pass = 0; pass < kPasses; ++pass) {
      timed_pass(daddr, &kCases[i], pass);
    }
  }
}

bool test_main(void) {
  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("usb_ehci: host started, core at %u kHz",
           (uint32_t)kClockFreqCpuHz / 1000);

  ibex_timeout_t timeout = ibex_timeout_init(kMountUsec);
  while (num_drives == 0) {
    poll();
    CHECK(!ibex_timeout_check(&timeout), "timed out: no drive mounted");
  }
  ibex_timeout_t settle = ibex_timeout_init(kSettleUsec);
  while (!ibex_timeout_check(&settle)) {
    poll();
  }
  for (size_t t = 0; t < ARRAYSIZE(kThresholds); ++t) {
    set_threshold(kThresholds[t]);
    LOG_INFO("THRESHOLD %u microframes", kThresholds[t]);
    for (size_t i = 0; i < num_drives; ++i) {
      measure(drives[i]);
    }
  }
  return true;
}
