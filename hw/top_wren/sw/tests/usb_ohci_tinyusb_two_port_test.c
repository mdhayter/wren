// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Enumerates USB devices on both of usb_ohci's root ports at once with
// TinyUSB's host stack, which numbers each root port as a host port (rhport) of
// its own: checks that TinyUSB's root-port count is the controller's, then that
// a device or hub enumerates on each root port, directly or behind a hub. That
// is enough to show both ports work; the hub, HID and MSC tests check each kind
// of device. Each device's IDs, speed and place are logged; any device or hub
// on each port will do. Board setup as for usb_ohci_smoketest, on the Nexys
// Video: something in each of the PMOD-USBHOST's USB-A ports.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/usb_ohci.h"
#include "sw/device/lib/dif/dif_usb_ohci.h"
#include "sw/device/lib/runtime/ibex.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"
#include "tusb.h"

OTTF_DEFINE_TEST_CONFIG();

// Long enough for both ports' devices to be reset and enumerated in turn.
static const uint32_t kTimeoutUsec = 15 * 1000 * 1000;

enum { kPorts = 2 };

// The first device or hub enumerated on each root port (directly or behind a
// hub): its address, or 0.
static volatile uint8_t seen[kPorts];

// Called for hubs and devices once their device descriptor has been read; the
// device has its address and its place on the bus.
void tuh_enum_descriptor_device_cb(uint8_t daddr,
                                   const tusb_desc_device_t *desc_device) {
  tuh_bus_info_t bus;
  bool have_bus = tuh_bus_info_get(daddr, &bus);
  LOG_INFO(
      "address %d: VID %04x, PID %04x, class %d, %s speed, root port %d, hub "
      "%d port %d",
      daddr, desc_device->idVendor, desc_device->idProduct,
      desc_device->bDeviceClass,
      tuh_speed_get(daddr) == TUSB_SPEED_LOW ? "low" : "full",
      have_bus ? bus.rhport : -1, have_bus ? bus.hub_addr : -1,
      have_bus ? bus.hub_port : -1);
  if (have_bus && bus.rhport < kPorts && seen[bus.rhport] == 0) {
    seen[bus.rhport] = daddr;
  }
}

// Called for devices, not for hubs.
void tuh_mount_cb(uint8_t daddr) { LOG_INFO("address %d mounted", daddr); }

void tuh_umount_cb(uint8_t daddr) { LOG_INFO("address %d unmounted", daddr); }

bool test_main(void) {
  // TinyUSB's root-port count is fixed when it is built (TUP_OHCI_RHPORTS);
  // the controller reports its own.
  dif_usb_ohci_t ohci;
  CHECK_DIF_OK(dif_usb_ohci_init_from_dt(kDtUsbOhci, &ohci));
  uint32_t num_ports;
  CHECK_DIF_OK(dif_usb_ohci_get_num_ports(&ohci, &num_ports));
  LOG_INFO("%d root ports; TinyUSB built for %d", num_ports, TUP_OHCI_RHPORTS);
  CHECK(num_ports == TUP_OHCI_RHPORTS,
        "the controller has %d root ports, TinyUSB was built for %d", num_ports,
        TUP_OHCI_RHPORTS);
  CHECK(num_ports == kPorts, "%d root ports, the test needs %d", num_ports,
        kPorts);

  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started (up to %d devices)", CFG_TUH_DEVICE_MAX);

  ibex_timeout_t timeout = ibex_timeout_init(kTimeoutUsec);
  while (seen[0] == 0 || seen[1] == 0) {
    // Polled: service the controller (all its root ports), then let the stack
    // run.
    tuh_int_handler(BOARD_TUH_RHPORT, false);
    tuh_task();
    if (ibex_timeout_check(&timeout)) {
      break;
    }
  }
  CHECK(seen[0] != 0, "nothing enumerated on root port 0");
  CHECK(seen[1] != 0, "nothing enumerated on root port 1");
  LOG_INFO("root port 0: address %d; root port 1: address %d", seen[0],
           seen[1]);
  return true;
}
