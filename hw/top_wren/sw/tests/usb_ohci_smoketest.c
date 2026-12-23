// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Copied (and modified) from Mocha's sw/device/tests/usb_ohci/smoketest.c.

// Bring-up test of the USB host controller usb_ohci: the block's STATUS and
// BUILD_CONFIG, the controller's revision, software reset and root hub, 1 ms
// frames with the frame number DMA'd into an HCCA in SRAM, power on every root
// port, and a port reset on each port with a device plugged in (none needed).
// On the Genesys 2, port 0 is the TUSB1210 (its host board setup: JP1 and JP2
// closed, nothing in J6, the device, if any, in J7) and port 1 has no pins.
// With JP1 open port 0 still reads as powered but has no VBUS, so a device
// never connects: the test passes with "no device connected". On the Nexys
// Video, and on the Genesys 2 with usbdev on the TUSB1210
// (genesys2_usbdev_ulpi): the PMOD-USBHOST in Pmod JC or JA, port 0 its upper
// USB-A port and port 1 its lower.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/usb_ohci.h"
#include "sw/device/lib/base/bitfield.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_usb_ohci.h"
#include "sw/device/lib/runtime/hart.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

#include "hw/top_wren/ip/usb_ohci/data/ohci_regs.h"  // Generated.

OTTF_DEFINE_TEST_CONFIG();

enum {
  kCcs = 1u << OHCI_RH_PORT_STATUS_0_CCS_0_BIT,
  kPes = 1u << OHCI_RH_PORT_STATUS_0_PES_0_BIT,
  kPss = 1u << OHCI_RH_PORT_STATUS_0_PSS_0_BIT,
  kPoci = 1u << OHCI_RH_PORT_STATUS_0_POCI_0_BIT,
  kPrs = 1u << OHCI_RH_PORT_STATUS_0_PRS_0_BIT,
  kPps = 1u << OHCI_RH_PORT_STATUS_0_PPS_0_BIT,
  kLsda = 1u << OHCI_RH_PORT_STATUS_0_LSDA_0_BIT,
  kPrsc = 1u << OHCI_RH_PORT_STATUS_0_PRSC_0_BIT,
  kPortChangesShift = OHCI_RH_PORT_STATUS_0_CSC_0_BIT,
  kPortChanges = 0x1fu << kPortChangesShift,
};

// The frame number the controller writes into the HCCA each frame (a 16-bit
// field at 0x80, OHCI 1.0a 4.4.1).
static const size_t kHccaFrameNumberWord = 0x80 / sizeof(uint32_t);

// The HCCA (256-byte aligned) in main SRAM, the one memory the controller's DMA
// reaches. Ibex has no data cache, so the controller's writes are visible as
// they land.
static volatile uint32_t hcca[64] __attribute__((aligned(256)));

static dif_usb_ohci_t ohci;

static uint32_t num_ports;

static uint32_t port_status(uint32_t port) {
  uint32_t ps;
  CHECK_DIF_OK(dif_usb_ohci_get_port_status(&ohci, port, &ps));
  return ps;
}

static void log_port(uint32_t port, uint32_t ps) {
  LOG_INFO(
      "port %d: connect %d, enabled %d, suspend %d, overcurrent %d, reset %d, "
      "power %d, low speed %d, changes 0x%x",
      port, (ps & kCcs) != 0, (ps & kPes) != 0, (ps & kPss) != 0,
      (ps & kPoci) != 0, (ps & kPrs) != 0, (ps & kPps) != 0, (ps & kLsda) != 0,
      (ps & kPortChanges) >> kPortChangesShift);
}

static bool any_connected(void) {
  for (uint32_t port = 0; port < num_ports; ++port) {
    if (port_status(port) & kCcs) {
      return true;
    }
  }
  return false;
}

bool test_main(void) {
  CHECK_DIF_OK(dif_usb_ohci_init_from_dt(kDtUsbOhci, &ohci));

  // The PHY side is out of reset once the TUSB1210 bridge has set the PHY up.
  dif_usb_ohci_status_t status;
  uint32_t waited_ms = 0;
  for (; waited_ms < 1000; ++waited_ms) {
    CHECK_DIF_OK(dif_usb_ohci_get_status(&ohci, &status));
    if (status.phy_active) {
      break;
    }
    busy_spin_micros(1000);
  }
  LOG_INFO("PHY side active after %d ms", waited_ms);
  CHECK(status.phy_active, "PHY side still in reset");

  // Revision, reset and the root hub.
  uint32_t rev;
  CHECK_DIF_OK(dif_usb_ohci_hc_read32(&ohci, OHCI_REVISION_REG_OFFSET, &rev));
  rev = bitfield_field32_read(rev, OHCI_REVISION_REV_FIELD);
  LOG_INFO("HcRevision 0x%x", rev);
  CHECK(rev == 0x10, "HcRevision 0x%x, expected 0x10", rev);
  CHECK_DIF_OK(dif_usb_ohci_reset(&ohci));
  dif_usb_ohci_state_t state;
  CHECK_DIF_OK(dif_usb_ohci_get_state(&ohci, &state));
  CHECK(state == kDifUsbOhciStateSuspend,
        "state %d after reset, expected suspend", state);
  dif_usb_ohci_config_t config;
  CHECK_DIF_OK(dif_usb_ohci_get_config(&ohci, &config));
  CHECK_DIF_OK(dif_usb_ohci_get_num_ports(&ohci, &num_ports));
  LOG_INFO("%d root ports (BUILD_CONFIG %d), PHY clock %d MHz", num_ports,
           config.num_ports, config.phy_clk_mhz);
  CHECK(num_ports == config.num_ports, "%d root ports, BUILD_CONFIG says %d",
        num_ports, config.num_ports);
  uint32_t desc_a;
  CHECK_DIF_OK(
      dif_usb_ohci_hc_read32(&ohci, OHCI_RH_DESCRIPTOR_A_REG_OFFSET, &desc_a));
  uint32_t potpgt =
      bitfield_field32_read(desc_a, OHCI_RH_DESCRIPTOR_A_POTPGT_FIELD);

  // Frames, and the frame number the controller DMAs into the HCCA.
  for (size_t i = 0; i < ARRAYSIZE(hcca); ++i) {
    hcca[i] = 0;
  }
  uint32_t hcca_addr = (uint32_t)(uintptr_t)hcca;
  CHECK_DIF_OK(dif_usb_ohci_start(&ohci, hcca_addr));
  CHECK_DIF_OK(dif_usb_ohci_get_state(&ohci, &state));
  CHECK(state == kDifUsbOhciStateOperational, "state %d, expected operational",
        state);

  uint16_t fn0, fn1;
  CHECK_DIF_OK(dif_usb_ohci_get_frame_number(&ohci, &fn0));
  busy_spin_micros(20000);
  CHECK_DIF_OK(dif_usb_ohci_get_frame_number(&ohci, &fn1));
  uint16_t hcca_fn = (uint16_t)hcca[kHccaFrameNumberWord];
  uint16_t frames = (uint16_t)(fn1 - fn0);
  LOG_INFO("frames %d -> %d in 20 ms; HCCA at 0x%x, frame number %d", fn0, fn1,
           hcca_addr, hcca_fn);
  CHECK(frames >= 18 && frames <= 22,
        "%d frames in 20 ms, expected 1 ms frames", frames);
  CHECK(hcca_fn != 0 && (uint16_t)(fn1 - hcca_fn) <= 2,
        "HCCA frame number %d not written by DMA", hcca_fn);

  // Power on every root port (power switching is ganged, so the first turns on
  // them all), then wait the power-on to power-good time (2 ms units).
  for (uint32_t port = 0; port < num_ports; ++port) {
    CHECK_DIF_OK(dif_usb_ohci_set_port_power(&ohci, port, kDifToggleEnabled));
  }
  uint32_t power_good_ms = 2 * potpgt;
  busy_spin_micros(1000 * (power_good_ms > 20 ? power_good_ms : 20));
  CHECK_DIF_OK(dif_usb_ohci_get_status(&ohci, &status));
  for (uint32_t port = 0; port < num_ports; ++port) {
    uint32_t ps = port_status(port);
    log_port(port, ps);
    CHECK(ps & kPps, "port %d not powered", port);
    CHECK(status.power & (1u << port), "STATUS.power[%d] not set", port);
    // Overcurrent: the VBUS switch's flag, or VBUS lost while the port is
    // powered.
    CHECK(!(ps & kPoci),
          "port %d overcurrent (VBUS switch flag, or VBUS lost: a short?)",
          port);
    CHECK(!(status.overcurrent & (1u << port)), "STATUS.overcurrent[%d] set",
          port);
  }

  // Devices, if there are any: wait for one to connect after power-up,
  // debounce (USB 2.0 7.1.7.3: 100 ms), by when the others have connected too,
  // then reset each port with a device.
  waited_ms = 0;
  while (!any_connected() && waited_ms < 5000) {
    busy_spin_micros(10000);
    waited_ms += 10;
  }
  if (any_connected()) {
    LOG_INFO("first device connected after %d ms", waited_ms);
    busy_spin_micros(100000);
  }
  for (uint32_t port = 0; port < num_ports; ++port) {
    if (!(port_status(port) & kCcs)) {
      LOG_INFO("port %d: no device connected (not a failure)", port);
      continue;
    }
    CHECK_DIF_OK(dif_usb_ohci_clear_port_changes(&ohci, port));
    CHECK_DIF_OK(dif_usb_ohci_reset_port(&ohci, port));
    waited_ms = 0;
    while (!(port_status(port) & kPrsc) && waited_ms < 100) {
      busy_spin_micros(1000);
      waited_ms++;
    }
    uint32_t ps = port_status(port);
    log_port(port, ps);
    LOG_INFO("port %d: reset took %d ms; device is %s speed", port, waited_ms,
             (ps & kLsda) ? "low" : "full");
    CHECK((ps & kPrsc) && !(ps & kPrs), "port %d reset did not complete", port);
    CHECK(ps & kPes, "port %d not enabled after reset", port);
  }

  // Leave the ports unpowered and the controller in reset.
  for (uint32_t port = 0; port < num_ports; ++port) {
    CHECK_DIF_OK(dif_usb_ohci_set_port_power(&ohci, port, kDifToggleDisabled));
  }
  CHECK_DIF_OK(dif_usb_ohci_reset(&ohci));
  return true;
}
