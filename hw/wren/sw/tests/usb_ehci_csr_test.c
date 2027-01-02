// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Checks usb_ehci's registers and its way to memory, without a device:
// 1. the EHCI registers' values after a hardware reset, and that the build
//    configuration and HCSPARAMS agree;
// 2. their read/write bits, and that read-only bits ignore writes;
// 3. what a software reset (USBCMD.HCRESET) restores;
// 4. that the controller runs both schedules from main SRAM: it takes the frame
//    list's rollover and the async advance doorbell, with their interrupt;
// 5. that a DMA access outside main SRAM ends in a host system error, with its
//    address, and that the controller works again after a reset.
// No port is powered, so nothing depends on what is plugged in.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/usb_ehci.h"
#include "sw/device/lib/base/bitfield.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_usb_ehci.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

#include "hw/top/usb_ehci_regs.h"  // Generated.

OTTF_DEFINE_TEST_CONFIG();

#define REG_BIT(reg_, field_) (1u << USB_EHCI_##reg_##_##field_##_BIT)
#define REG_FIELD(reg_, field_) \
  (USB_EHCI_##reg_##_##field_##_MASK << USB_EHCI_##reg_##_##field_##_OFFSET)

enum {
  // Reads of a register while waiting for the controller. The longest wait is
  // for a frame: 60,000 cycles in Verilator, where all clocks are the same.
  kPolls = 100 * 1000,
  kFrameListEntries = 1024,
  // A link pointer's terminate bit, and its type for a queue head.
  kLinkTerminate = 1u << 0,
  kLinkQueueHead = 1u << 1,
  // A queue head's words, its H bit and high speed in the second, one
  // transaction per microframe in the third, and Halted in its token.
  kQhWords = 12,
  kQhCharacteristics = (64u << 16) | (1u << 15) | (2u << 12),
  kQhCapabilities = 1u << 30,
  kQhTokenHalted = 1u << 6,
  // The last microframe before FRINDEX passes the end of the frame list.
  kFrindexBeforeRollover = kFrameListEntries * 8 - 1,
};

// The controller reads both by DMA. Volatile, as it may write the queue head.
static volatile uint32_t frame_list[kFrameListEntries]
    __attribute__((aligned(4096)));
static volatile uint32_t queue_head[kQhWords] __attribute__((aligned(32)));

static dif_usb_ehci_t ehci;

static uint32_t reg_read(ptrdiff_t offset) {
  return mmio_region_read32(ehci.base_addr, offset);
}

static void reg_write(ptrdiff_t offset, uint32_t value) {
  mmio_region_write32(ehci.base_addr, offset, value);
}

// Waits until all of `bits` read 1 (or all 0) and returns the register.
static uint32_t reg_wait(const char *name, ptrdiff_t offset, uint32_t bits,
                         bool set) {
  uint32_t value = 0;
  for (size_t i = 0; i < kPolls; ++i) {
    value = reg_read(offset);
    if ((value & bits) == (set ? bits : 0)) {
      return value;
    }
  }
  CHECK(false, "%s: 0x%08x, waiting for 0x%08x to be %d", name, value, bits,
        set);
  return value;
}

typedef struct reg_check {
  const char *name;
  ptrdiff_t offset;
  uint32_t resval;
  // The bits that read back what is written, while the controller is halted.
  uint32_t rw;
} reg_check_t;

#define REG_CHECK(reg_, rw_)                  \
  {                                           \
      .name = #reg_,                          \
      .offset = USB_EHCI_##reg_##_REG_OFFSET, \
      .resval = USB_EHCI_##reg_##_REG_RESVAL, \
      .rw = (rw_),                            \
  }

static const reg_check_t kRegs[] = {
    REG_CHECK(HCCAPBASE, 0),
    // Not RS, HCRESET or IAAD, which start something.
    REG_CHECK(USBCMD, REG_FIELD(USBCMD, ITC) | REG_BIT(USBCMD, ASE) |
                          REG_BIT(USBCMD, PSE)),
    REG_CHECK(USBSTS, 0),
    REG_CHECK(USBINTR, REG_BIT(USBINTR, USBINT_EN) |
                           REG_BIT(USBINTR, USBERRINT_EN) |
                           REG_BIT(USBINTR, PCD_EN) | REG_BIT(USBINTR, FLR_EN) |
                           REG_BIT(USBINTR, HSE_EN) | REG_BIT(USBINTR, IAA_EN)),
    REG_CHECK(CTRLDSSEGMENT, 0),
    REG_CHECK(PERIODICLISTBASE, REG_FIELD(PERIODICLISTBASE, BASE)),
    REG_CHECK(ASYNCLISTADDR, REG_FIELD(ASYNCLISTADDR, LPL)),
    REG_CHECK(CONFIGFLAG, REG_BIT(CONFIGFLAG, CF)),
    REG_CHECK(USBMODE, REG_FIELD(USBMODE, CM)),
};

static void check_reset_values(const char *when) {
  for (size_t i = 0; i < ARRAYSIZE(kRegs); ++i) {
    uint32_t value = reg_read(kRegs[i].offset);
    CHECK(value == kRegs[i].resval, "%s: 0x%08x after %s, expected 0x%08x",
          kRegs[i].name, value, when, kRegs[i].resval);
  }
  uint32_t frindex = reg_read(USB_EHCI_FRINDEX_REG_OFFSET);
  CHECK(frindex == USB_EHCI_FRINDEX_REG_RESVAL, "FRINDEX: 0x%08x after %s",
        frindex, when);
}

static void check_configuration(void) {
  dif_usb_ehci_config_t config;
  CHECK_DIF_OK(dif_usb_ehci_get_config(&ehci, &config));
  LOG_INFO("BUILD_CONFIG: %d ports, %d slots, companion %d, root-port TT %d",
           config.num_ports, config.num_slots, config.companion,
           config.root_port_tt);
  CHECK(config.num_ports >= 1 && config.num_ports <= USB_EHCI_PARAM_MAX_PORTS);
  CHECK(config.root_port_tt, "no root-port TT: full speed needs it");

  uint32_t ports = config.companion ? config.num_ports : 0;
  uint32_t expected = USB_EHCI_HCSPARAMS_REG_RESVAL;
  expected = bitfield_field32_write(expected, USB_EHCI_HCSPARAMS_N_PORTS_FIELD,
                                    config.num_ports);
  expected = bitfield_field32_write(expected, USB_EHCI_HCSPARAMS_N_CC_FIELD,
                                    config.companion);
  expected =
      bitfield_field32_write(expected, USB_EHCI_HCSPARAMS_N_PCC_FIELD, ports);
  uint32_t value = reg_read(USB_EHCI_HCSPARAMS_REG_OFFSET);
  CHECK(value == expected, "HCSPARAMS: 0x%08x, expected 0x%08x", value,
        expected);
  // The isochronous scheduling threshold is a parameter; the rest is fixed.
  value = reg_read(USB_EHCI_HCCPARAMS_REG_OFFSET);
  CHECK((value & ~REG_FIELD(HCCPARAMS, IST)) == USB_EHCI_HCCPARAMS_REG_RESVAL,
        "HCCPARAMS: 0x%08x", value);

  for (uint32_t port = 0; port < config.num_ports; ++port) {
    dif_usb_ehci_port_status_t status;
    CHECK_DIF_OK(dif_usb_ehci_get_port_status(&ehci, port, &status));
    CHECK(!status.powered && !status.connected && !status.enabled &&
              !status.in_reset && !status.connect_change,
          "port %d not idle after reset", port);
  }
  dif_usb_ehci_port_status_t status;
  CHECK(dif_usb_ehci_get_port_status(&ehci, config.num_ports, &status) ==
            kDifBadArg,
        "a port too many");
}

static void check_access(void) {
  for (size_t i = 0; i < ARRAYSIZE(kRegs); ++i) {
    const reg_check_t *reg = &kRegs[i];
    // USBCMD's bits that start something stay 0, and USBSTS has no bit set
    // that a write could clear.
    uint32_t ones = UINT32_MAX;
    if (reg->offset == USB_EHCI_USBCMD_REG_OFFSET) {
      ones &= ~(REG_BIT(USBCMD, RS) | REG_BIT(USBCMD, HCRESET) |
                REG_BIT(USBCMD, IAAD));
    }
    uint32_t fixed = reg->resval & ~reg->rw;
    reg_write(reg->offset, ones);
    uint32_t value = reg_read(reg->offset);
    CHECK(value == (fixed | reg->rw), "%s: wrote ones, read 0x%08x", reg->name,
          value);
    reg_write(reg->offset, 0);
    value = reg_read(reg->offset);
    CHECK(value == fixed, "%s: wrote 0, read 0x%08x", reg->name, value);
    // Left with every bit set, for the software reset to clear.
    reg_write(reg->offset, ones);
  }
}

static void set_up_schedules(uint32_t async_addr) {
  for (size_t i = 0; i < kFrameListEntries; ++i) {
    frame_list[i] = kLinkTerminate;
  }
  uint32_t qh_addr = (uint32_t)(uintptr_t)queue_head;
  for (size_t i = 0; i < kQhWords; ++i) {
    queue_head[i] = 0;
  }
  // The head of the asynchronous list, alone in it and with nothing to do.
  queue_head[0] = qh_addr | kLinkQueueHead;
  queue_head[1] = kQhCharacteristics;
  queue_head[2] = kQhCapabilities;
  queue_head[4] = kLinkTerminate;
  queue_head[5] = kLinkTerminate;
  queue_head[6] = kQhTokenHalted;

  reg_write(USB_EHCI_PERIODICLISTBASE_REG_OFFSET,
            (uint32_t)(uintptr_t)frame_list);
  reg_write(USB_EHCI_ASYNCLISTADDR_REG_OFFSET, async_addr);
}

static void check_irq(bool expected) {
  bool pending;
  CHECK_DIF_OK(
      dif_usb_ehci_irq_is_pending(&ehci, kDifUsbEhciIrqEhci, &pending));
  CHECK(pending == expected, "INTR_STATE.EHCI is %d, expected %d", pending,
        expected);
}

static void check_schedules(void) {
  static const uint32_t kIrqs = REG_BIT(USBSTS, FLR) | REG_BIT(USBSTS, IAA);
  static const uint32_t kRunning = REG_BIT(USBSTS, ASS) | REG_BIT(USBSTS, PSS);
  set_up_schedules((uint32_t)(uintptr_t)queue_head);
  // USBINTR has the same bit positions as USBSTS.
  reg_write(USB_EHCI_USBINTR_REG_OFFSET, kIrqs);
  reg_write(USB_EHCI_FRINDEX_REG_OFFSET, kFrindexBeforeRollover);
  check_irq(false);

  // An interrupt threshold of one microframe.
  uint32_t command = bitfield_field32_write(0, USB_EHCI_USBCMD_ITC_FIELD, 1) |
                     REG_BIT(USBCMD, ASE) | REG_BIT(USBCMD, PSE);
  reg_write(USB_EHCI_USBCMD_REG_OFFSET, command);
  CHECK_DIF_OK(dif_usb_ehci_set_running(&ehci, kDifToggleEnabled));
  reg_wait("USBSTS", USB_EHCI_USBSTS_REG_OFFSET, kRunning, true);
  reg_write(USB_EHCI_USBCMD_REG_OFFSET,
            command | REG_BIT(USBCMD, RS) | REG_BIT(USBCMD, IAAD));
  uint32_t status = reg_wait("USBSTS", USB_EHCI_USBSTS_REG_OFFSET, kIrqs, true);
  CHECK((status & REG_BIT(USBSTS, HSE)) == 0, "host system error: 0x%08x",
        status);
  check_irq(true);
  uint32_t frindex = reg_read(USB_EHCI_FRINDEX_REG_OFFSET);
  CHECK(frindex > kFrindexBeforeRollover, "FRINDEX: 0x%x", frindex);

  CHECK_DIF_OK(dif_usb_ehci_set_running(&ehci, kDifToggleDisabled));
  reg_write(USB_EHCI_USBSTS_REG_OFFSET, kIrqs);
  check_irq(false);
  CHECK(queue_head[6] == kQhTokenHalted, "queue head's token: 0x%08x",
        queue_head[6]);
}

static void check_dma_error(void) {
  // The block's own registers: the controller has no way there.
  uint32_t bad_addr = (uint32_t)(uintptr_t)ehci.base_addr.base;
  set_up_schedules(bad_addr);
  reg_write(USB_EHCI_USBINTR_REG_OFFSET, REG_BIT(USBINTR, HSE_EN));
  reg_write(USB_EHCI_USBCMD_REG_OFFSET,
            REG_BIT(USBCMD, ASE) | REG_BIT(USBCMD, RS));
  reg_wait("USBSTS", USB_EHCI_USBSTS_REG_OFFSET,
           REG_BIT(USBSTS, HSE) | REG_BIT(USBSTS, HCHALTED), true);
  check_irq(true);
  uint32_t address;
  CHECK_DIF_OK(dif_usb_ehci_get_dma_error_address(&ehci, &address));
  CHECK(address >= bad_addr && address < bad_addr + kQhWords * sizeof(uint32_t),
        "DMA_ERR_ADDR: 0x%08x, expected the queue head at 0x%08x", address,
        bad_addr);
}

bool test_main(void) {
  CHECK_DIF_OK(dif_usb_ehci_init_from_dt(kDtUsbEhci, &ehci));
  reg_wait("STATUS", USB_EHCI_STATUS_REG_OFFSET, REG_BIT(STATUS, USB_ACTIVE),
           true);

  check_reset_values("a hardware reset");
  check_configuration();
  LOG_INFO("reset values and configuration match");

  check_access();
  LOG_INFO("access: %d registers match", (int)ARRAYSIZE(kRegs));

  CHECK_DIF_OK(dif_usb_ehci_reset(&ehci));
  // Host mode, which dif_usb_ehci_reset() selected.
  uint32_t mode = reg_read(USB_EHCI_USBMODE_REG_OFFSET);
  CHECK(mode == REG_FIELD(USBMODE, CM), "USBMODE: 0x%x", mode);
  reg_write(USB_EHCI_USBMODE_REG_OFFSET, 0);
  check_reset_values("a software reset");
  LOG_INFO("software reset: registers restored");

  check_schedules();
  LOG_INFO("schedules run: frame list rollover and async advance");

  check_dma_error();
  CHECK_DIF_OK(dif_usb_ehci_reset(&ehci));
  check_schedules();
  LOG_INFO("DMA error reported, and the controller runs again after a reset");

  CHECK_DIF_OK(dif_usb_ehci_reset(&ehci));
  return true;
}
