// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Manual: echoes what is typed on a USB keyboard on usb_ohci to the UART, with
// TinyUSB's host stack and HID class driver. Waits for a boot keyboard
// interface to mount, then logs each key as it is pressed (printable keys as
// their character with Shift applied, others by keycode), until Enter ends the
// line; the test passes once Enter is pressed after at least one other key, and
// fails if nothing is typed within kTypingUsec. While it waits for keys, the
// keyboard's LEDs blink (SET_REPORT requests between its reports), to show the
// test is listening. Someone has to type: the target is tagged manual. With hub
// support, so the keyboard may be directly on a root port (J7 on the Genesys 2,
// either of the PMOD-USBHOST's ports on the Nexys Video) or behind a hub there;
// board setup as for usb_ohci_smoketest.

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
static const uint32_t kMountUsec = 15 * 1000 * 1000;
// How long to wait for someone to type a line.
static const uint32_t kTypingUsec = 120 * 1000 * 1000;
// How long the LEDs stay on, then off, while the test waits for keys.
static const uint32_t kBlinkUsec = 500 * 1000;

enum {
  // A boot keyboard report: modifiers, a reserved byte and six keycodes.
  kBootReportSize = sizeof(hid_keyboard_report_t),
  kLineMax = 80,
};

static const uint8_t kAllLeds =
    KEYBOARD_LED_NUMLOCK | KEYBOARD_LED_CAPSLOCK | KEYBOARD_LED_SCROLLLOCK;

static const uint8_t kShift =
    KEYBOARD_MODIFIER_LEFTSHIFT | KEYBOARD_MODIFIER_RIGHTSHIFT;

// For each keycode, its character without and with Shift (0: none).
static const uint8_t kKeycodeToAscii[128][2] = {HID_KEYCODE_TO_ASCII};

static volatile uint8_t kbd_addr;
static volatile uint8_t kbd_idx;

// The previous report's keys: a key in a report but not in the previous one
// has just been pressed.
static uint8_t prev_keys[6];

static char line[kLineMax + 1];
static size_t line_len;
static volatile size_t keys_pressed;
static volatile bool enter_pressed;

// The boot keyboard's output report (the LEDs): sent by a control transfer, so
// the controller reads it by DMA (main SRAM).
CFG_TUH_MEM_SECTION CFG_TUH_MEM_ALIGN static uint8_t leds;
static volatile bool set_report_busy;
static volatile bool set_report_failed;

void tuh_hid_mount_cb(uint8_t daddr, uint8_t idx, const uint8_t *report_desc,
                      uint16_t desc_len) {
  (void)report_desc;
  (void)desc_len;
  if (tuh_hid_interface_protocol(daddr, idx) == HID_ITF_PROTOCOL_KEYBOARD &&
      kbd_addr == 0) {
    kbd_idx = idx;
    kbd_addr = daddr;
  }
}

void tuh_hid_umount_cb(uint8_t daddr, uint8_t idx) {
  (void)idx;
  if (daddr == kbd_addr) {
    LOG_INFO("keyboard unmounted");
    kbd_addr = 0;
  }
}

static bool was_pressed(uint8_t keycode) {
  for (size_t i = 0; i < sizeof(prev_keys); ++i) {
    if (prev_keys[i] == keycode) {
      return true;
    }
  }
  return false;
}

static void key_pressed(uint8_t keycode, uint8_t modifiers) {
  if (keycode == HID_KEY_ENTER) {
    enter_pressed = true;
    return;
  }
  ++keys_pressed;
  uint8_t ch = keycode < 128
                   ? kKeycodeToAscii[keycode][(modifiers & kShift) ? 1 : 0]
                   : 0;
  if (ch >= 0x20 && ch < 0x7f) {
    LOG_INFO("key '%c'", ch);
    if (line_len < kLineMax) {
      line[line_len++] = (char)ch;
    }
  } else if (keycode == HID_KEY_BACKSPACE) {
    LOG_INFO("key Backspace");
    if (line_len > 0) {
      --line_len;
    }
  } else {
    LOG_INFO("key %02x (modifiers %02x)", keycode, modifiers);
  }
}

void tuh_hid_report_received_cb(uint8_t daddr, uint8_t idx,
                                const uint8_t *report, uint16_t len) {
  if (daddr == kbd_addr && idx == kbd_idx && len >= kBootReportSize) {
    const hid_keyboard_report_t *kbd = (const hid_keyboard_report_t *)report;
    for (size_t i = 0; i < sizeof(kbd->keycode); ++i) {
      uint8_t keycode = kbd->keycode[i];
      // 1 to 3: the keyboard's error codes (rollover, POST failure, undefined).
      if (keycode > 3 && !was_pressed(keycode)) {
        key_pressed(keycode, kbd->modifier);
      }
    }
    for (size_t i = 0; i < sizeof(prev_keys); ++i) {
      prev_keys[i] = kbd->keycode[i];
    }
  }
  // Ask for the next report.
  tuh_hid_receive_report(daddr, idx);
}

void tuh_hid_set_report_complete_cb(uint8_t daddr, uint8_t idx,
                                    uint8_t report_id, uint8_t report_type,
                                    uint16_t len) {
  (void)daddr;
  (void)idx;
  (void)report_id;
  (void)report_type;
  if (len != sizeof(leds)) {
    set_report_failed = true;
  }
  set_report_busy = false;
}

// Starts setting the keyboard's LEDs, unless a request is still in flight.
static void set_leds(uint8_t value) {
  if (set_report_busy) {
    return;
  }
  leds = value;
  set_report_busy = true;
  if (!tuh_hid_set_report(kbd_addr, kbd_idx, 0, HID_REPORT_TYPE_OUTPUT, &leds,
                          sizeof(leds))) {
    set_report_busy = false;
    set_report_failed = true;
  }
}

// Polled: services the controller, then lets the stack run.
static void poll(void) {
  tuh_int_handler(BOARD_TUH_RHPORT, false);
  tuh_task();
}

bool test_main(void) {
  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started (hub and HID support)");

  ibex_timeout_t timeout = ibex_timeout_init(kMountUsec);
  while (kbd_addr == 0) {
    poll();
    CHECK(!ibex_timeout_check(&timeout), "timed out: no boot keyboard mounted");
  }
  uint16_t vid = 0;
  uint16_t pid = 0;
  tuh_vid_pid_get(kbd_addr, &vid, &pid);
  LOG_INFO("keyboard %04x:%04x mounted (%s speed)", vid, pid,
           tuh_speed_get(kbd_addr) == TUSB_SPEED_LOW ? "low" : "full");
  CHECK(tuh_hid_receive_report(kbd_addr, kbd_idx),
        "could not start receiving reports");
  LOG_INFO("type a line on the keyboard, then Enter (within %d s)",
           kTypingUsec / 1000000);

  timeout = ibex_timeout_init(kTypingUsec);
  ibex_timeout_t blink = ibex_timeout_init(kBlinkUsec);
  bool leds_on = true;
  set_leds(kAllLeds);
  while (!(enter_pressed && keys_pressed > 0)) {
    poll();
    CHECK(!set_report_failed, "SET_REPORT (LEDs) failed");
    if (ibex_timeout_check(&blink) && !set_report_busy) {
      leds_on = !leds_on;
      set_leds(leds_on ? kAllLeds : 0);
      blink = ibex_timeout_init(kBlinkUsec);
    }
    CHECK(kbd_addr != 0, "keyboard unplugged");
    CHECK(!ibex_timeout_check(&timeout), "timed out: %d key(s), no Enter",
          keys_pressed);
    if (enter_pressed && keys_pressed == 0) {
      LOG_INFO("Enter before any other key: type a line first");
      enter_pressed = false;
    }
  }
  // LEDs off.
  while (set_report_busy) {
    poll();
  }
  set_leds(0);
  while (set_report_busy) {
    poll();
  }
  CHECK(!set_report_failed, "SET_REPORT (LEDs off) failed");
  line[line_len] = '\0';
  LOG_INFO("typed (%d key(s)): \"%s\"", keys_pressed, line);
  return true;
}
