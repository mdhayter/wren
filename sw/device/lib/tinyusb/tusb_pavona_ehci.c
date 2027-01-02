// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The start of usb_ehci for TinyUSB's EHCI driver, which leaves this to the
// platform. Its OHCI driver starts the controller itself.

#include <stdbool.h>
#include <stdint.h>

#include "host/hcd.h"
#include "hw/top/dt/usb_ehci.h"
#include "portable/ehci/ehci_api.h"
#include "sw/device/lib/base/bitfield.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_usb_ehci.h"
#include "sw/device/lib/runtime/ibex.h"
#include "tusb.h"

#include "hw/top/usb_ehci_regs.h"  // Generated.

// How long the PHY side may take to come out of reset.
static const uint32_t kUsbActiveTimeoutUsec = 1000 * 1000;

// The interrupt threshold, in microframes of 125 us: the controller reports
// completed transfers at the end of that many, to polling software too. 8 is
// the reset value. 1 makes short transfers faster, but with it control requests
// to a low-speed keyboard behind a hub fail at times. The cause isn't known
// yet.
static const uint32_t kInterruptThreshold = 8;

// Resets the controller and starts it with TinyUSB's schedules. The top's first
// usb_ehci, from the devicetree.
bool hcd_init(uint8_t rhport, const tusb_rhport_init_t *rh_init) {
  (void)rh_init;
  dif_usb_ehci_t ehci;
  if (dif_usb_ehci_init_from_dt(kDtUsbEhciFirst, &ehci) != kDifOk) {
    return false;
  }
  ibex_timeout_t timeout = ibex_timeout_init(kUsbActiveTimeoutUsec);
  dif_usb_ehci_status_t status;
  do {
    if (ibex_timeout_check(&timeout) ||
        dif_usb_ehci_get_status(&ehci, &status) != kDifOk) {
      return false;
    }
  } while (!status.usb_active);
  if (dif_usb_ehci_reset(&ehci) != kDifOk) {
    return false;
  }

  // Only while the controller is halted, as after the reset. TinyUSB's driver
  // keeps the field.
  uint32_t command =
      mmio_region_read32(ehci.base_addr, USB_EHCI_USBCMD_REG_OFFSET);
  mmio_region_write32(ehci.base_addr, USB_EHCI_USBCMD_REG_OFFSET,
                      bitfield_field32_write(command, USB_EHCI_USBCMD_ITC_FIELD,
                                             kInterruptThreshold));

  uint32_t base = (uint32_t)(uintptr_t)ehci.base_addr.base;
  if (!ehci_init(rhport, base + USB_EHCI_HCCAPBASE_REG_OFFSET,
                 base + USB_EHCI_USBCMD_REG_OFFSET)) {
    return false;
  }
  // The driver's interrupt handler, polled from now on, takes a controller that
  // has not started yet for one that has failed.
  if (dif_usb_ehci_set_running(&ehci, kDifToggleEnabled) != kDifOk) {
    return false;
  }
  // The driver leaves this out, as ChipIdea's controllers don't have it: the
  // ports are this controller's.
  mmio_region_write32(ehci.base_addr, USB_EHCI_CONFIGFLAG_REG_OFFSET,
                      1u << USB_EHCI_CONFIGFLAG_CF_BIT);
  return true;
}

bool hcd_deinit(uint8_t rhport) { return ehci_deinit(rhport); }
