// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Enumerates a USB hub on a root port of usb_ohci and the devices behind it
// with TinyUSB's host stack and hub driver, and checks that behind the hub
// there are a full-speed mass storage device (a flash drive) and a low-speed
// HID device (a keyboard or mouse): the low-speed device's packets go through
// the hub with PRE. Each device's IDs, speed, hub port and interfaces are
// logged; any hub, flash drive and low-speed HID device will do. Board setup as
// for usb_ohci_smoketest, with the hub on a root port (J7 on the Genesys 2,
// either of the PMOD-USBHOST's ports on the Nexys Video) and the two devices in
// it.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "sw/device/lib/runtime/ibex.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"
#include "tusb.h"

OTTF_DEFINE_TEST_CONFIG();

// Long enough for the hub and then each device behind it to be reset and
// enumerated in turn.
static const uint32_t kTimeoutUsec = 15 * 1000 * 1000;

// Hubs and devices: TinyUSB gives devices addresses 1 to CFG_TUH_DEVICE_MAX and
// hubs the next CFG_TUH_HUB.
enum { kMaxAddr = CFG_TUH_DEVICE_MAX + CFG_TUH_HUB };

typedef struct device_info {
  bool enumerated;  // The device descriptor has been read.
  bool mounted;     // Configured, with its class drivers.
  uint8_t device_class;
  bool has_msc;  // An interface of class 8, mass storage.
  bool has_hid;  // An interface of class 3, HID.
} device_info_t;

static volatile device_info_t devices[kMaxAddr + 1];

void tuh_enum_descriptor_device_cb(uint8_t daddr,
                                   const tusb_desc_device_t *desc_device) {
  if (daddr > kMaxAddr) {
    return;
  }
  devices[daddr].enumerated = true;
  devices[daddr].device_class = desc_device->bDeviceClass;
  LOG_INFO("address %d: VID %04x, PID %04x, class %d, max packet %d", daddr,
           desc_device->idVendor, desc_device->idProduct,
           desc_device->bDeviceClass, desc_device->bMaxPacketSize0);
}

// Records which classes the configuration's interfaces have.
bool tuh_enum_descriptor_configuration_cb(
    uint8_t daddr, uint8_t cfg_index,
    const tusb_desc_configuration_t *desc_config) {
  (void)cfg_index;
  if (daddr > kMaxAddr) {
    return true;
  }
  const uint8_t *desc = (const uint8_t *)desc_config;
  size_t total = desc_config->wTotalLength;
  if (total > CFG_TUH_ENUMERATION_BUFSIZE) {
    total = CFG_TUH_ENUMERATION_BUFSIZE;
  }
  size_t offset = 0;
  while (offset + 2 <= total) {
    uint8_t len = desc[offset];
    if (len < 2 || offset + len > total) {
      break;
    }
    if (desc[offset + 1] == TUSB_DESC_INTERFACE &&
        len >= sizeof(tusb_desc_interface_t)) {
      const tusb_desc_interface_t *itf =
          (const tusb_desc_interface_t *)&desc[offset];
      LOG_INFO("address %d: interface %d, class %d, subclass %d, protocol %d",
               daddr, itf->bInterfaceNumber, itf->bInterfaceClass,
               itf->bInterfaceSubClass, itf->bInterfaceProtocol);
      if (itf->bInterfaceClass == TUSB_CLASS_MSC) {
        devices[daddr].has_msc = true;
      } else if (itf->bInterfaceClass == TUSB_CLASS_HID) {
        devices[daddr].has_hid = true;
      }
    }
    offset += len;
  }
  return true;
}

// Called for devices, not for hubs.
void tuh_mount_cb(uint8_t daddr) {
  tuh_bus_info_t bus;
  bool have_bus = tuh_bus_info_get(daddr, &bus);
  LOG_INFO("address %d mounted: %s speed, hub %d port %d", daddr,
           tuh_speed_get(daddr) == TUSB_SPEED_LOW ? "low" : "full",
           have_bus ? bus.hub_addr : -1, have_bus ? bus.hub_port : -1);
  if (daddr <= kMaxAddr) {
    devices[daddr].mounted = true;
  }
}

void tuh_umount_cb(uint8_t daddr) { LOG_INFO("address %d unmounted", daddr); }

// The hub's address, if one has been enumerated: 0 otherwise.
static uint8_t hub_addr(void) {
  for (uint8_t a = 1; a <= kMaxAddr; ++a) {
    if (devices[a].enumerated && devices[a].device_class == TUSB_CLASS_HUB) {
      return a;
    }
  }
  return 0;
}

// A mounted device behind hub `hub` at `speed` with an interface of the given
// kind: its address, or 0 if there is none.
static uint8_t find_device(uint8_t hub, tusb_speed_t speed, bool msc) {
  for (uint8_t a = 1; a <= CFG_TUH_DEVICE_MAX; ++a) {
    tuh_bus_info_t bus;
    if (!devices[a].mounted || !tuh_bus_info_get(a, &bus) ||
        bus.hub_addr != hub || tuh_speed_get(a) != speed) {
      continue;
    }
    if (msc ? devices[a].has_msc : devices[a].has_hid) {
      return a;
    }
  }
  return 0;
}

bool test_main(void) {
  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started (hub support, up to %d devices)", CFG_TUH_DEVICE_MAX);

  ibex_timeout_t timeout = ibex_timeout_init(kTimeoutUsec);
  uint8_t hub = 0;
  uint8_t drive = 0;
  uint8_t hid = 0;
  while (!(hub != 0 && drive != 0 && hid != 0)) {
    // Polled: service the controller, then let the stack run.
    tuh_int_handler(BOARD_TUH_RHPORT, false);
    tuh_task();
    hub = hub_addr();
    if (hub != 0) {
      drive = find_device(hub, TUSB_SPEED_FULL, /*msc=*/true);
      hid = find_device(hub, TUSB_SPEED_LOW, /*msc=*/false);
    }
    if (ibex_timeout_check(&timeout)) {
      break;
    }
  }
  CHECK(hub != 0, "no hub enumerated on the root port");
  CHECK(drive != 0, "no full-speed mass storage device mounted behind the hub");
  CHECK(hid != 0, "no low-speed HID device mounted behind the hub");
  LOG_INFO("hub at address %d; flash drive at %d, low-speed HID device at %d",
           hub, drive, hid);
  return true;
}
