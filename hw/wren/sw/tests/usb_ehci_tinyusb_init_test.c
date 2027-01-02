// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Starts TinyUSB's host stack on usb_ehci and polls it for ten frames, by when
// the controller has read every queue head of the driver's polling tree, then
// checks that the controller runs both schedules without an error, with the
// interrupt threshold of tusb_pavona_ehci.c and its port powered. Needs no
// device, so it shows in Verilator that TinyUSB's driver and the controller
// agree on the registers and the lists.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/usb_ehci.h"
#include "sw/device/lib/base/bitfield.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_usb_ehci.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"
#include "tusb.h"

#include "hw/top/usb_ehci_regs.h"  // Generated.

OTTF_DEFINE_TEST_CONFIG();

enum {
  // Microframes to run for, and polls to give up after: a frame is 60,000
  // cycles in Verilator, where all clocks are the same.
  kMicroframes = 10 * 8,
  kPolls = 100 * 1000,
  kInterruptThreshold = 8,
};

bool test_main(void) {
  dif_usb_ehci_t ehci;
  CHECK_DIF_OK(dif_usb_ehci_init_from_dt(kDtUsbEhciFirst, &ehci));

  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started");

  uint32_t frindex = 0;
  for (size_t i = 0; i < kPolls && frindex < kMicroframes; ++i) {
    tuh_int_handler(BOARD_TUH_RHPORT, false);
    tuh_task();
    frindex = mmio_region_read32(ehci.base_addr, USB_EHCI_FRINDEX_REG_OFFSET);
  }
  CHECK(frindex >= kMicroframes, "stopped at microframe %d", frindex);

  uint32_t status =
      mmio_region_read32(ehci.base_addr, USB_EHCI_USBSTS_REG_OFFSET);
  uint32_t running =
      (1u << USB_EHCI_USBSTS_ASS_BIT) | (1u << USB_EHCI_USBSTS_PSS_BIT);
  uint32_t failed =
      (1u << USB_EHCI_USBSTS_HSE_BIT) | (1u << USB_EHCI_USBSTS_HCHALTED_BIT);
  CHECK((status & (running | failed)) == running, "USBSTS: 0x%08x", status);
  uint32_t threshold = bitfield_field32_read(
      mmio_region_read32(ehci.base_addr, USB_EHCI_USBCMD_REG_OFFSET),
      USB_EHCI_USBCMD_ITC_FIELD);
  CHECK(threshold == kInterruptThreshold, "interrupt threshold %d", threshold);
  dif_usb_ehci_port_status_t port;
  CHECK_DIF_OK(dif_usb_ehci_get_port_status(&ehci, 0, &port));
  CHECK(port.powered, "port 0 not powered");
  LOG_INFO("%d microframes, USBSTS 0x%08x", frindex, status);

  CHECK(tusb_deinit(BOARD_TUH_RHPORT), "tusb_deinit failed");
  return true;
}
