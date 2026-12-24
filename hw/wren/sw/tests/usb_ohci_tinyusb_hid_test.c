// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Drives a USB keyboard on usb_ohci with TinyUSB's host stack and HID class
// driver: waits for a boot keyboard interface to mount, checks that the driver
// put it in the boot protocol, and flashes the keyboard's Num, Caps and Scroll
// Lock LEDs with two SET_REPORT requests, each of which must succeed. The
// keyboard's speed, place and HID interfaces are logged; any keyboard with a
// boot interface will do (typically a low-speed one, whose packets behind a
// full-speed hub go with PRE). With hub support, so the keyboard may be
// directly on a root port (J7 on the Genesys 2, either of the PMOD-USBHOST's
// ports on the Nexys Video) or behind a hub there; board setup as for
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

// Long enough for a hub and the keyboard behind it to be enumerated.
static const uint32_t kTimeoutUsec = 15 * 1000 * 1000;
// How long the LEDs stay on.
static const uint32_t kLedOnUsec = 500 * 1000;

static const uint8_t kAllLeds =
    KEYBOARD_LED_NUMLOCK | KEYBOARD_LED_CAPSLOCK | KEYBOARD_LED_SCROLLLOCK;

static volatile uint8_t kbd_addr;
static volatile uint8_t kbd_idx;
static volatile bool set_report_done;
static volatile uint16_t set_report_len;

// The boot keyboard's output report (the LEDs): sent by a control transfer, so
// the controller reads it by DMA (main SRAM).
CFG_TUH_MEM_SECTION CFG_TUH_MEM_ALIGN static uint8_t leds;

void tuh_hid_mount_cb(uint8_t daddr, uint8_t idx, const uint8_t *report_desc,
                      uint16_t desc_len) {
  (void)report_desc;
  uint8_t protocol = tuh_hid_interface_protocol(daddr, idx);
  tuh_itf_info_t info;
  uint8_t itf_num =
      tuh_hid_itf_get_info(daddr, idx, &info) ? info.desc.bInterfaceNumber : 0;
  LOG_INFO(
      "HID interface %d of address %d: interface protocol %d (%s), report "
      "descriptor %d bytes",
      itf_num, daddr, protocol,
      protocol == HID_ITF_PROTOCOL_KEYBOARD ? "boot keyboard"
      : protocol == HID_ITF_PROTOCOL_MOUSE  ? "boot mouse"
                                            : "none",
      desc_len);
  if (protocol == HID_ITF_PROTOCOL_KEYBOARD && kbd_addr == 0) {
    kbd_idx = idx;
    kbd_addr = daddr;
  }
}

void tuh_hid_umount_cb(uint8_t daddr, uint8_t idx) {
  LOG_INFO("HID interface %d of address %d unmounted", idx, daddr);
  if (daddr == kbd_addr) {
    kbd_addr = 0;
  }
}

void tuh_hid_set_report_complete_cb(uint8_t daddr, uint8_t idx,
                                    uint8_t report_id, uint8_t report_type,
                                    uint16_t len) {
  (void)daddr;
  (void)idx;
  (void)report_id;
  (void)report_type;
  set_report_len = len;
  set_report_done = true;
}

// Polled: services the controller, then lets the stack run.
static void poll(void) {
  tuh_int_handler(BOARD_TUH_RHPORT, false);
  tuh_task();
}

// Sets the keyboard's LEDs with a SET_REPORT (output) request.
static void set_leds(uint8_t value, ibex_timeout_t *timeout) {
  leds = value;
  set_report_done = false;
  CHECK(tuh_hid_set_report(kbd_addr, kbd_idx, 0, HID_REPORT_TYPE_OUTPUT, &leds,
                           sizeof(leds)),
        "SET_REPORT refused");
  while (!set_report_done) {
    poll();
    CHECK(!ibex_timeout_check(timeout), "timed out setting the LEDs");
  }
  CHECK(set_report_len == sizeof(leds), "SET_REPORT (LEDs %02x) failed", value);
}

bool test_main(void) {
  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started (hub and HID support)");

  ibex_timeout_t timeout = ibex_timeout_init(kTimeoutUsec);
  while (kbd_addr == 0) {
    poll();
    CHECK(!ibex_timeout_check(&timeout), "timed out: no boot keyboard mounted");
  }
  // Let the driver finish with the keyboard's other interfaces.
  ibex_timeout_t settle = ibex_timeout_init(100 * 1000);
  while (!ibex_timeout_check(&settle)) {
    poll();
  }

  uint8_t daddr = kbd_addr;
  tuh_bus_info_t bus;
  bool have_bus = tuh_bus_info_get(daddr, &bus);
  uint16_t vid = 0;
  uint16_t pid = 0;
  tuh_vid_pid_get(daddr, &vid, &pid);
  LOG_INFO(
      "keyboard %04x:%04x at address %d: %s speed, hub %d port %d, %d HID "
      "interface(s)",
      vid, pid, daddr, tuh_speed_get(daddr) == TUSB_SPEED_LOW ? "low" : "full",
      have_bus ? bus.hub_addr : -1, have_bus ? bus.hub_port : -1,
      tuh_hid_itf_get_count(daddr));
  uint8_t protocol = tuh_hid_get_protocol(daddr, kbd_idx);
  CHECK(protocol == HID_PROTOCOL_BOOT, "keyboard in protocol %d, not boot",
        protocol);

  LOG_INFO("LEDs on");
  set_leds(kAllLeds, &timeout);
  ibex_timeout_t on = ibex_timeout_init(kLedOnUsec);
  while (!ibex_timeout_check(&on)) {
    poll();
  }
  set_leds(0, &timeout);
  LOG_INFO("LEDs off: boot keyboard working");
  return true;
}
