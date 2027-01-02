// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Bring-up test of the USB host controller usb_ehci with its PHY: the block's
// status and configuration, software reset, 125 us microframes, power on every
// root port, and a port reset on each port with a device plugged in (none
// needed), after which the port must be enabled at full or low speed.
// On the Nexys Video, port 0 is the upper USB-A port of a PMOD-USBHOST in Pmod
// JC; the module's power is always on.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/usb_ehci.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_usb_ehci.h"
#include "sw/device/lib/runtime/hart.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

#include "hw/top/usb_ehci_regs.h"  // Generated.

OTTF_DEFINE_TEST_CONFIG();

static dif_usb_ehci_t ehci;

static uint32_t num_ports;

static dif_usb_ehci_port_status_t port_status(uint32_t port) {
  dif_usb_ehci_port_status_t status;
  CHECK_DIF_OK(dif_usb_ehci_get_port_status(&ehci, port, &status));
  return status;
}

static void log_port(uint32_t port, const dif_usb_ehci_port_status_t *status) {
  LOG_INFO(
      "port %d: connected %d, enabled %d, in reset %d, powered %d, overcurrent "
      "%d, speed %d",
      port, status->connected, status->enabled, status->in_reset,
      status->powered, status->overcurrent, status->speed);
}

static bool any_connected(void) {
  for (uint32_t port = 0; port < num_ports; ++port) {
    if (port_status(port).connected) {
      return true;
    }
  }
  return false;
}

static void reset_port(uint32_t port) {
  CHECK_DIF_OK(dif_usb_ehci_clear_port_changes(&ehci, port));
  CHECK_DIF_OK(dif_usb_ehci_set_port_reset(&ehci, port, kDifToggleEnabled));
  busy_spin_micros(50 * 1000);
  CHECK(port_status(port).in_reset, "port %d not in reset", port);
  CHECK_DIF_OK(dif_usb_ehci_set_port_reset(&ehci, port, kDifToggleDisabled));
  // The controller ends the reset within 2 ms.
  uint32_t waited_us = 0;
  while (port_status(port).in_reset && waited_us < 3000) {
    busy_spin_micros(100);
    waited_us += 100;
  }
  dif_usb_ehci_port_status_t status = port_status(port);
  log_port(port, &status);
  CHECK(!status.in_reset, "port %d: reset did not end", port);
  CHECK(status.connected && status.enabled, "port %d not enabled after reset",
        port);
  CHECK(status.speed == kDifUsbEhciSpeedFull ||
            status.speed == kDifUsbEhciSpeedLow,
        "port %d at speed %d", port, status.speed);
  LOG_INFO("port %d: reset ended after %d us; device is %s speed", port,
           waited_us, status.speed == kDifUsbEhciSpeedLow ? "low" : "full");
}

bool test_main(void) {
  CHECK_DIF_OK(dif_usb_ehci_init_from_dt(kDtUsbEhci, &ehci));

  dif_usb_ehci_status_t status;
  uint32_t waited_ms = 0;
  for (; waited_ms < 1000; ++waited_ms) {
    CHECK_DIF_OK(dif_usb_ehci_get_status(&ehci, &status));
    if (status.usb_active) {
      break;
    }
    busy_spin_micros(1000);
  }
  CHECK(status.usb_active, "PHY side still in reset");
  dif_usb_ehci_config_t config;
  CHECK_DIF_OK(dif_usb_ehci_get_config(&ehci, &config));
  num_ports = config.num_ports;
  LOG_INFO("PHY side active after %d ms; %d root ports", waited_ms, num_ports);
  CHECK_DIF_OK(dif_usb_ehci_reset(&ehci));

  // Microframes, with no schedule enabled.
  CHECK_DIF_OK(dif_usb_ehci_set_running(&ehci, kDifToggleEnabled));
  mmio_region_write32(ehci.base_addr, USB_EHCI_CONFIGFLAG_REG_OFFSET,
                      1u << USB_EHCI_CONFIGFLAG_CF_BIT);
  uint32_t first =
      mmio_region_read32(ehci.base_addr, USB_EHCI_FRINDEX_REG_OFFSET);
  busy_spin_micros(20 * 1000);
  uint32_t last =
      mmio_region_read32(ehci.base_addr, USB_EHCI_FRINDEX_REG_OFFSET);
  uint32_t uframes = (last - first) & USB_EHCI_FRINDEX_FRINDEX_MASK;
  LOG_INFO("%d microframes in 20 ms", uframes);
  CHECK(uframes >= 156 && uframes <= 168,
        "%d microframes in 20 ms, expected 160", uframes);

  for (uint32_t port = 0; port < num_ports; ++port) {
    CHECK_DIF_OK(dif_usb_ehci_set_port_power(&ehci, port, kDifToggleEnabled));
  }
  busy_spin_micros(20 * 1000);
  CHECK_DIF_OK(dif_usb_ehci_get_status(&ehci, &status));
  for (uint32_t port = 0; port < num_ports; ++port) {
    dif_usb_ehci_port_status_t ps = port_status(port);
    log_port(port, &ps);
    CHECK(ps.powered && (status.power & (1u << port)), "port %d not powered",
          port);
    CHECK(!ps.overcurrent && !(status.overcurrent & (1u << port)),
          "port %d overcurrent", port);
  }

  // Wait for a first device, then debounce (USB 2.0 section 7.1.7.3: 100 ms),
  // by when the others have connected too.
  waited_ms = 0;
  while (!any_connected() && waited_ms < 5000) {
    busy_spin_micros(10 * 1000);
    waited_ms += 10;
  }
  if (any_connected()) {
    LOG_INFO("first device connected after %d ms", waited_ms);
    busy_spin_micros(100 * 1000);
  }
  for (uint32_t port = 0; port < num_ports; ++port) {
    if (port_status(port).connected) {
      reset_port(port);
    } else {
      LOG_INFO("port %d: no device connected (not a failure)", port);
    }
  }

  // Leaves the controller halted and the ports unpowered.
  CHECK_DIF_OK(dif_usb_ehci_reset(&ehci));
  return true;
}
