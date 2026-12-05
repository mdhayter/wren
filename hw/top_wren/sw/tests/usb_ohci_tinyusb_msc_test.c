// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Reads a USB flash drive on usb_ohci with TinyUSB's host stack and mass
// storage class driver: waits for the drive to mount (the driver reads its
// capacity), reads its first block and checks that it holds an MBR partition
// table: the boot signature, at least one partition, and every partition's boot
// flag and extent inside the drive. A drive formatted without a partition
// table has a FAT boot sector there instead: its parameters are checked
// against the drive, and the first block of its first FAT is read and checked
// to start with the media byte. Its capacity and partitions (or FAT volume)
// are logged; any flash drive with an MBR (or a GPT's protective MBR) or a FAT
// file system on the whole drive will do. With hub support, so the drive may
// be directly on the root port (J7 on the Genesys 2, the PMOD-USBHOST's upper
// port on the Nexys Video) or behind a hub there; board setup as for
// usb_ohci_smoketest.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "sw/device/lib/runtime/ibex.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"
#include "tusb.h"

OTTF_DEFINE_TEST_CONFIG();

// Long enough for a hub and the drive behind it to be enumerated, and for the
// drive to become ready.
static const uint32_t kTimeoutUsec = 15 * 1000 * 1000;

enum {
  kBlockSize = 512,
  kLun = 0,
  // The MBR: four 16-byte partition entries, then the boot signature.
  kMbrPartitionOffset = 446,
  kMbrPartitionCount = 4,
  kMbrPartitionSize = 16,
  kMbrSignatureOffset = 510,
  kMbrTypeGptProtective = 0xee,
  // A FAT boot sector's BIOS parameter block (Microsoft's FAT specification,
  // 3.1 to 3.3).
  kFatBytesPerSectorOffset = 11,
  kFatSectorsPerClusterOffset = 13,
  kFatReservedSectorsOffset = 14,
  kFatCountOffset = 16,
  kFatTotalSectors16Offset = 19,
  kFatMediaOffset = 21,
  kFatSectorsPerFat16Offset = 22,
  kFatTotalSectors32Offset = 32,
  kFatSectorsPerFat32Offset = 36,
  kFat16BootSigOffset = 38,
  kFat16LabelOffset = 43,
  kFat32BootSigOffset = 66,
  kFat32LabelOffset = 71,
  kFatBootSig = 0x29,
  kFatLabelChars = 11,
  // The GPT header (UEFI 2.10 5.3.2) and its partition entries (5.3.3).
  kGptHeaderLba = 1,
  kGptRevision = 0x00010000,
  kGptMyLbaOffset = 24,
  kGptFirstUsableOffset = 40,
  kGptLastUsableOffset = 48,
  kGptEntriesLbaOffset = 72,
  kGptEntryCountOffset = 80,
  kGptEntrySizeOffset = 84,
  kGptEntrySize = 128,
  kGptEntryFirstLbaOffset = 32,
  kGptEntryLastLbaOffset = 40,
  kGptEntryNameOffset = 56,
  kGptEntryNameChars = 36,
};

// The block read last: the controller writes it by DMA (main SRAM).
CFG_TUH_MEM_SECTION CFG_TUH_MEM_ALIGN static uint8_t block[kBlockSize];

static volatile uint8_t msc_addr;
static volatile bool read_done;
static volatile bool read_ok;

void tuh_msc_mount_cb(uint8_t daddr) {
  tuh_bus_info_t bus;
  bool have_bus = tuh_bus_info_get(daddr, &bus);
  LOG_INFO("mass storage device at address %d (%s, hub %d port %d)", daddr,
           tuh_speed_get(daddr) == TUSB_SPEED_LOW ? "low speed" : "full speed",
           have_bus ? bus.hub_addr : -1, have_bus ? bus.hub_port : -1);
  msc_addr = daddr;
}

void tuh_msc_umount_cb(uint8_t daddr) {
  LOG_INFO("mass storage device at address %d unmounted", daddr);
  if (daddr == msc_addr) {
    msc_addr = 0;
  }
}

static bool read_complete(uint8_t daddr,
                          const tuh_msc_complete_data_t *cb_data) {
  (void)daddr;
  read_ok = cb_data->csw->status == MSC_CSW_STATUS_PASSED;
  if (!read_ok) {
    LOG_INFO("READ(10) failed: CSW status %d", cb_data->csw->status);
  }
  read_done = true;
  return true;
}

// Polled: services the controller, then lets the stack run.
static void poll(void) {
  tuh_int_handler(BOARD_TUH_RHPORT, false);
  tuh_task();
}

// Reads block `lba` of the drive at `daddr` into `block`.
static void read_block(uint8_t daddr, uint32_t lba, ibex_timeout_t *timeout) {
  read_done = false;
  CHECK(tuh_msc_read10(daddr, kLun, block, lba, 1, read_complete, 0),
        "READ(10) of block %u refused", lba);
  while (!read_done) {
    poll();
    CHECK(!ibex_timeout_check(timeout), "timed out reading block %u", lba);
  }
  CHECK(read_ok, "reading block %u failed", lba);
}

static uint32_t read_le32(const uint8_t *p) {
  return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 |
         (uint32_t)p[3] << 24;
}

static uint16_t read_le16(const uint8_t *p) {
  return (uint16_t)(p[0] | p[1] << 8);
}

// A 64-bit little-endian block number, which must fit in 32 bits on a drive
// READ(10) can address.
static uint32_t read_lba64(const uint8_t *p, const char *what) {
  CHECK(read_le32(&p[4]) == 0, "%s: block number above 32 bits", what);
  return read_le32(p);
}

// Checks the MBR in `block` (block 0, with the boot signature) against a drive
// of `block_count` blocks. Returns
// whether it is a GPT's protective MBR.
static bool check_mbr(uint32_t block_count) {
  size_t partitions = 0;
  bool protective = false;
  for (size_t i = 0; i < kMbrPartitionCount; ++i) {
    const uint8_t *entry = &block[kMbrPartitionOffset + i * kMbrPartitionSize];
    uint8_t boot = entry[0];
    uint8_t type = entry[4];
    uint32_t first = read_le32(&entry[8]);
    uint32_t count = read_le32(&entry[12]);
    if (type == 0) {
      continue;
    }
    ++partitions;
    LOG_INFO("MBR partition %d: type %02x, boot flag %02x, blocks %u to %u",
             i + 1, type, boot, first, first + count - 1);
    CHECK(boot == 0x00 || boot == 0x80, "MBR partition %d: boot flag %02x",
          i + 1, boot);
    if (type == kMbrTypeGptProtective) {
      protective = true;
      // It may give the whole drive as 0xffffffff blocks.
      if (count == UINT32_MAX) {
        continue;
      }
    }
    CHECK(count > 0 && first > 0 && first < block_count &&
              count <= block_count - first,
          "MBR partition %d: blocks %u+%u outside the drive's %u", i + 1, first,
          count, block_count);
  }
  CHECK(partitions > 0, "block 0: no partitions");
  CHECK(!protective || partitions == 1,
        "a protective MBR with other partitions");
  return protective;
}

// Whether `block` (block 0, with the boot signature) is a FAT boot sector
// rather than an MBR: a jump instruction, then a BIOS parameter block with
// 512-byte sectors, a power-of-two cluster size, reserved sectors (the boot
// sector at least), one or two FATs and a valid media byte. An MBR's boot code
// doesn't hold all of these.
static bool is_fat_boot_sector(void) {
  uint8_t per_cluster = block[kFatSectorsPerClusterOffset];
  uint8_t media = block[kFatMediaOffset];
  return (block[0] == 0xeb || block[0] == 0xe9) &&
         read_le16(&block[kFatBytesPerSectorOffset]) == kBlockSize &&
         per_cluster != 0 && (per_cluster & (per_cluster - 1)) == 0 &&
         read_le16(&block[kFatReservedSectorsOffset]) != 0 &&
         (block[kFatCountOffset] == 1 || block[kFatCountOffset] == 2) &&
         (media == 0xf0 || media >= 0xf8);
}

// Checks the FAT boot sector in `block` against a drive of `block_count`
// blocks. Returns the block of the first FAT and the media byte it must start
// with.
static uint32_t check_fat_boot_sector(uint32_t block_count, uint8_t *media) {
  uint32_t total = read_le16(&block[kFatTotalSectors16Offset]);
  if (total == 0) {
    total = read_le32(&block[kFatTotalSectors32Offset]);
  }
  // FAT32 has no 16-bit FAT size; its boot signature and label sit later.
  uint32_t per_fat = read_le16(&block[kFatSectorsPerFat16Offset]);
  bool fat32 = per_fat == 0;
  if (fat32) {
    per_fat = read_le32(&block[kFatSectorsPerFat32Offset]);
  }
  size_t sig = fat32 ? kFat32BootSigOffset : kFat16BootSigOffset;
  char label[kFatLabelChars + 1] = "";
  if (block[sig] == kFatBootSig) {
    size_t at = fat32 ? kFat32LabelOffset : kFat16LabelOffset;
    for (size_t c = 0; c < kFatLabelChars; ++c) {
      uint8_t ch = block[at + c];
      label[c] = (ch >= 0x20 && ch < 0x7f) ? (char)ch : '?';
    }
    label[kFatLabelChars] = '\0';
  }
  uint32_t reserved = read_le16(&block[kFatReservedSectorsOffset]);
  *media = block[kFatMediaOffset];
  LOG_INFO(
      "block 0: %s boot sector (no partition table): %u blocks, %u per "
      "cluster, %u FAT(s) of %u blocks from block %u, media %02x, label "
      "\"%s\"",
      fat32 ? "FAT32" : "FAT12/16", total, block[kFatSectorsPerClusterOffset],
      block[kFatCountOffset], per_fat, reserved, *media, label);
  CHECK(total > reserved && total <= block_count,
        "FAT volume of %u blocks on a drive of %u", total, block_count);
  CHECK(per_fat > 0 && reserved + block[kFatCountOffset] * per_fat < total,
        "FATs (%u of %u blocks from block %u) outside the volume of %u",
        block[kFatCountOffset], per_fat, reserved, total);
  return reserved;
}

// Checks the first block of the first FAT, in `block`: its first entry holds
// the media byte, then all ones (FAT12, FAT16 and FAT32 alike).
static void check_fat(uint32_t lba, uint8_t media) {
  LOG_INFO("block %u (first FAT): %02x %02x %02x %02x", lba, block[0], block[1],
           block[2], block[3]);
  CHECK(block[0] == media && block[1] == 0xff && block[2] == 0xff,
        "first FAT entry %02x %02x %02x, expected %02x ff ff", block[0],
        block[1], block[2], media);
}

typedef struct gpt_entries {
  uint32_t lba;
  uint32_t count;
  uint32_t first_usable;
  uint32_t last_usable;
} gpt_entries_t;

// Checks the GPT header in `block` against a drive of `block_count` blocks.
static gpt_entries_t check_gpt_header(uint32_t block_count) {
  static const char kSignature[] = "EFI PART";
  for (size_t i = 0; i < sizeof(kSignature) - 1; ++i) {
    CHECK(block[i] == (uint8_t)kSignature[i], "block 1: no GPT signature");
  }
  CHECK(read_le32(&block[8]) == kGptRevision, "GPT revision %08x",
        read_le32(&block[8]));
  CHECK(read_lba64(&block[kGptMyLbaOffset], "GPT header") == kGptHeaderLba,
        "GPT header: not at block 1");
  gpt_entries_t entries = {
      .lba = read_lba64(&block[kGptEntriesLbaOffset], "GPT entries"),
      .count = read_le32(&block[kGptEntryCountOffset]),
      .first_usable = read_lba64(&block[kGptFirstUsableOffset], "GPT"),
      .last_usable = read_lba64(&block[kGptLastUsableOffset], "GPT"),
  };
  uint32_t entry_size = read_le32(&block[kGptEntrySizeOffset]);
  LOG_INFO(
      "GPT: %u partition entries of %u bytes at block %u, usable blocks %u "
      "to %u",
      entries.count, entry_size, entries.lba, entries.first_usable,
      entries.last_usable);
  CHECK(entry_size == kGptEntrySize, "GPT entry size %u", entry_size);
  CHECK(entries.count > 0, "GPT: no partition entries");
  CHECK(entries.lba > kGptHeaderLba && entries.lba < entries.first_usable,
        "GPT: entries at block %u, before the usable blocks %u", entries.lba,
        entries.first_usable);
  CHECK(entries.first_usable <= entries.last_usable &&
            entries.last_usable < block_count,
        "GPT: usable blocks %u to %u outside the drive's %u",
        entries.first_usable, entries.last_usable, block_count);
  return entries;
}

// Checks the GPT partition entries in `block` (the first block of them).
static void check_gpt_entries(const gpt_entries_t *entries) {
  size_t per_block = kBlockSize / kGptEntrySize;
  size_t n = entries->count < per_block ? entries->count : per_block;
  size_t partitions = 0;
  for (size_t i = 0; i < n; ++i) {
    const uint8_t *entry = &block[i * kGptEntrySize];
    bool used = false;
    for (size_t b = 0; b < 16; ++b) {
      used |= entry[b] != 0;  // The partition type GUID: zero if unused.
    }
    if (!used) {
      continue;
    }
    ++partitions;
    uint32_t first = read_lba64(&entry[kGptEntryFirstLbaOffset], "partition");
    uint32_t last = read_lba64(&entry[kGptEntryLastLbaOffset], "partition");
    char name[kGptEntryNameChars + 1];
    size_t len = 0;
    for (size_t c = 0; c < kGptEntryNameChars; ++c) {
      uint16_t ch = (uint16_t)(entry[kGptEntryNameOffset + 2 * c] |
                               entry[kGptEntryNameOffset + 2 * c + 1] << 8);
      if (ch == 0) {
        break;
      }
      name[len++] = (ch >= 0x20 && ch < 0x7f) ? (char)ch : '?';
    }
    name[len] = '\0';
    LOG_INFO("GPT partition %d: blocks %u to %u, \"%s\"", i + 1, first, last,
             name);
    CHECK(first >= entries->first_usable && first <= last &&
              last <= entries->last_usable,
          "GPT partition %d: blocks %u to %u outside the usable %u to %u",
          i + 1, first, last, entries->first_usable, entries->last_usable);
  }
  CHECK(partitions > 0, "GPT: no partitions in the first %u entries", n);
}

bool test_main(void) {
  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started (hub and mass storage support)");

  ibex_timeout_t timeout = ibex_timeout_init(kTimeoutUsec);
  while (msc_addr == 0 || !tuh_msc_ready(msc_addr)) {
    poll();
    CHECK(
        !ibex_timeout_check(&timeout), "timed out (%s)",
        msc_addr == 0 ? "no mass storage device mounted" : "device not ready");
  }
  uint8_t daddr = msc_addr;
  uint32_t block_count = tuh_msc_get_block_count(daddr, kLun);
  uint32_t block_size = tuh_msc_get_block_size(daddr, kLun);
  LOG_INFO("capacity: %u blocks of %u bytes", block_count, block_size);
  CHECK(block_size == kBlockSize, "block size %u, expected %u", block_size,
        kBlockSize);
  CHECK(block_count > 0, "no blocks");

  read_block(daddr, 0, &timeout);
  CHECK(block[kMbrSignatureOffset] == 0x55 &&
            block[kMbrSignatureOffset + 1] == 0xaa,
        "block 0: no boot signature (%02x %02x)", block[kMbrSignatureOffset],
        block[kMbrSignatureOffset + 1]);
  if (is_fat_boot_sector()) {
    uint8_t media;
    uint32_t fat_lba = check_fat_boot_sector(block_count, &media);
    read_block(daddr, fat_lba, &timeout);
    check_fat(fat_lba, media);
    LOG_INFO("valid FAT volume");
  } else if (check_mbr(block_count)) {
    read_block(daddr, kGptHeaderLba, &timeout);
    gpt_entries_t entries = check_gpt_header(block_count);
    read_block(daddr, entries.lba, &timeout);
    check_gpt_entries(&entries);
    LOG_INFO("valid GPT partition table");
  } else {
    LOG_INFO("valid MBR partition table");
  }
  return true;
}
