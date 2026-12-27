// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Checks what a USB keyboard on usb_ohci types, with TinyUSB's host stack and
// HID class driver and nobody at the keys. The keyboard is a digikbd
// (https://github.com/mdhayter/digikbd): a small low-speed device that types
// known text when the host asks for it with the keyboard LEDs, as described in
// its PROTOCOL.md. Each round asks for its four responses: the version, a
// sentence, every printable character, and random digits with a CRC.
//
// digikbd can lose an LED report that it has acknowledged, so a request without
// an answer is a miss, and is repeated. Misses are logged; kMaxTries in a row
// fail the test. An answer with wrong text fails it at once.
//
// With hub support, so the digikbd may be directly on a root port or behind a
// hub there, and other devices may be present; board setup as for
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

// Long enough for digikbd's bootloader (about 5 s after power-on, as another
// USB device) and for a hub and the keyboard behind it to be enumerated.
static const uint32_t kMountUsec = 20 * 1000 * 1000;
// How long each LED state is held: digikbd acts on a state after 50 ms.
static const uint32_t kHoldUsec = 120 * 1000;
// The pause before a request: digikbd ignores LED changes until it has sent the
// release of the last answer's Enter.
static const uint32_t kQuietUsec = 100 * 1000;
// How long a SET_REPORT request may take.
static const uint32_t kSetReportUsec = 1000 * 1000;
// How long after the request an answer may start, and then take to type.
static const uint32_t kStartUsec = 2 * 1000 * 1000;
static const uint32_t kTypingUsec = 5 * 1000 * 1000;
// The warm-up's time between LED reports.
static const uint32_t kWarmUpUsec = 33 * 1000;

enum {
  kVendorId = 0x16c0,
  kProductId = 0x27db,
  // A boot keyboard report: modifiers, a reserved byte and six keycodes.
  kBootReportSize = sizeof(hid_keyboard_report_t),
  // Longer than the longest response, the 98 characters of 'B'.
  kLineMax = 120,
  kWarmUpReports = 30,
  kRounds = 2,
  kMaxTries = 3,
};

static const uint8_t kNumLed = KEYBOARD_LED_NUMLOCK;
static const uint8_t kScrollLed = KEYBOARD_LED_SCROLLLOCK;
static const uint8_t kAllLeds =
    KEYBOARD_LED_NUMLOCK | KEYBOARD_LED_CAPSLOCK | KEYBOARD_LED_SCROLLLOCK;

static const uint8_t kShift =
    KEYBOARD_MODIFIER_LEFTSHIFT | KEYBOARD_MODIFIER_RIGHTSHIFT;

static const char kTextA[] =
    "<A:The quick brown fox jumps over the lazy dog 0123456789>";
static const char kTextV[] = "<V:digikbd 1>";
// 'R': hexadecimal digits at 'x', and the CRC of the text from kCrcStart up to
// the last colon.
static const char kPatternR[] = "<R:xxxxxxxx:xxxx:xx:xx:xx:xx>";
enum {
  kCrcStart = 3,
  kCrcEnd = 25,
};

// For each keycode, its character without and with Shift (0: none).
static const uint8_t kKeycodeToAscii[128][2] = {HID_KEYCODE_TO_ASCII};

static volatile uint8_t kbd_addr;
static volatile uint8_t kbd_idx;

// The previous report's keys: a key in a report but not in the previous one
// has just been pressed.
static uint8_t prev_keys[6];

// What has been typed since the last request, without the Enter that ends it.
static char line[kLineMax + 1];
static volatile size_t line_len;
static volatile bool line_done;
// A keycode without a character, or a line that is too long.
static volatile uint8_t bad_key;
static volatile bool line_overflow;

// The boot keyboard's output report (the LEDs): sent by a control transfer, so
// the controller reads it by DMA (main SRAM).
CFG_TUH_MEM_SECTION CFG_TUH_MEM_ALIGN static uint8_t leds;
static volatile bool set_report_busy;
static volatile bool set_report_failed;
// LED reports sent so far, to compare with the number digikbd received.
static uint32_t leds_sent;

// The fields of digikbd's last 'R' response, and leds_sent at the time.
typedef struct random_response {
  bool valid;
  uint32_t value;
  uint32_t received;
  uint32_t damaged;
  uint32_t sent;
} random_response_t;
static random_response_t last_r;

void tuh_hid_mount_cb(uint8_t daddr, uint8_t idx, const uint8_t *report_desc,
                      uint16_t desc_len) {
  (void)report_desc;
  (void)desc_len;
  uint16_t vid = 0;
  uint16_t pid = 0;
  tuh_vid_pid_get(daddr, &vid, &pid);
  if (tuh_hid_interface_protocol(daddr, idx) == HID_ITF_PROTOCOL_KEYBOARD &&
      vid == kVendorId && pid == kProductId && kbd_addr == 0) {
    kbd_idx = idx;
    kbd_addr = daddr;
  } else {
    LOG_INFO("ignoring HID interface %d of %04x:%04x", idx, vid, pid);
  }
}

void tuh_hid_umount_cb(uint8_t daddr, uint8_t idx) {
  (void)idx;
  if (daddr == kbd_addr) {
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
    line[line_len] = '\0';
    line_done = true;
    return;
  }
  uint8_t ch = keycode < 128
                   ? kKeycodeToAscii[keycode][(modifiers & kShift) ? 1 : 0]
                   : 0;
  if (ch < 0x20 || ch >= 0x7f) {
    bad_key = keycode;
  } else if (line_len == kLineMax) {
    line_overflow = true;
  } else {
    line[line_len] = (char)ch;
    ++line_len;
  }
}

void tuh_hid_report_received_cb(uint8_t daddr, uint8_t idx,
                                const uint8_t *report, uint16_t len) {
  if (daddr != kbd_addr || idx != kbd_idx) {
    return;
  }
  if (len >= kBootReportSize) {
    const hid_keyboard_report_t *kbd = (const hid_keyboard_report_t *)report;
    for (size_t i = 0; i < sizeof(kbd->keycode); ++i) {
      uint8_t keycode = kbd->keycode[i];
      if (keycode != 0 && !was_pressed(keycode)) {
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

// Polled: services the controller, then lets the stack run.
static void poll(void) {
  tuh_int_handler(BOARD_TUH_RHPORT, false);
  tuh_task();
}

// Polls, and checks that the keyboard is still there and typing characters.
static void poll_keyboard(void) {
  poll();
  CHECK(kbd_addr != 0, "digikbd unplugged");
  CHECK(bad_key == 0, "keycode %02x has no character", bad_key);
  CHECK(!line_overflow, "more than %d characters without Enter", kLineMax);
}

static void poll_for(uint32_t usec) {
  ibex_timeout_t timeout = ibex_timeout_init(usec);
  while (!ibex_timeout_check(&timeout)) {
    poll_keyboard();
  }
}

// Sets the keyboard's LEDs and holds them for `hold_usec`.
static void set_leds(uint8_t value, uint32_t hold_usec) {
  leds = value;
  set_report_busy = true;
  CHECK(tuh_hid_set_report(kbd_addr, kbd_idx, 0, HID_REPORT_TYPE_OUTPUT, &leds,
                           sizeof(leds)),
        "could not start SET_REPORT (LEDs)");
  ibex_timeout_t timeout = ibex_timeout_init(kSetReportUsec);
  while (set_report_busy) {
    poll_keyboard();
    CHECK(!ibex_timeout_check(&timeout), "SET_REPORT (LEDs) timed out");
  }
  CHECK(!set_report_failed, "SET_REPORT (LEDs) failed");
  ++leds_sent;
  poll_for(hold_usec);
}

// Harmless LED reports, for digikbd to tune its clock on.
static void warm_up(void) {
  for (size_t i = 0; i < kWarmUpReports; ++i) {
    set_leds(i % 2 == 0 ? kNumLed : 0, kWarmUpUsec);
  }
}

static bool line_is(const char *text) {
  size_t i = 0;
  while (text[i] != '\0' && line[i] == text[i]) {
    ++i;
  }
  return line[i] == text[i];
}

// "<B:", every character from '!' to '~', and ">".
static bool line_is_b(void) {
  if (line_len != 3 + ('~' - '!' + 1) + 1 || line[0] != '<' || line[1] != 'B' ||
      line[2] != ':' || line[line_len - 1] != '>') {
    return false;
  }
  for (size_t i = 3; i < line_len - 1; ++i) {
    if (line[i] != (char)('!' + (i - 3))) {
      return false;
    }
  }
  return true;
}

// The value of a lowercase hexadecimal digit, or -1.
static int hex_digit(char ch) {
  if (ch >= '0' && ch <= '9') {
    return ch - '0';
  }
  if (ch >= 'a' && ch <= 'f') {
    return ch - 'a' + 10;
  }
  return -1;
}

static uint32_t hex_field(size_t start, size_t digits) {
  uint32_t value = 0;
  for (size_t i = start; i < start + digits; ++i) {
    value = (value << 4) | (uint32_t)hex_digit(line[i]);
  }
  return value;
}

// CRC-8/SMBUS: polynomial 0x07, initial value 0.
static uint8_t crc8(const char *text, size_t len) {
  uint8_t crc = 0;
  for (size_t i = 0; i < len; ++i) {
    crc ^= (uint8_t)text[i];
    for (size_t bit = 0; bit < 8; ++bit) {
      crc = (uint8_t)((crc & 0x80) ? (crc << 1) ^ 0x07 : crc << 1);
    }
  }
  return crc;
}

// kPatternR with a correct CRC.
static bool line_is_r(void) {
  if (line_len != sizeof(kPatternR) - 1) {
    return false;
  }
  for (size_t i = 0; i < line_len; ++i) {
    if (kPatternR[i] == 'x' ? hex_digit(line[i]) < 0
                            : line[i] != kPatternR[i]) {
      return false;
    }
  }
  return hex_field(kCrcEnd + 1, 2) ==
         crc8(&line[kCrcStart], kCrcEnd - kCrcStart);
}

// Whether the line is the right response to `command`.
static bool line_answers(char command) {
  switch (command) {
    case 'A':
      return line_is(kTextA);
    case 'B':
      return line_is_b();
    case 'R':
      return line_is_r();
    case 'V':
      return line_is(kTextV);
    default:
      return false;
  }
}

static uint8_t command_leds(char command) {
  switch (command) {
    case 'A':
      return kNumLed;
    case 'B':
      return kScrollLed;
    case 'R':
      return kNumLed | kScrollLed;
    default:
      return kAllLeds;
  }
}

// Checks that an 'R' response is fresh, and logs digikbd's counts since the
// last one: they tell its own misses from the host's (PROTOCOL.md, Lost
// reports).
static void random_response(void) {
  random_response_t r = {
      .valid = true,
      .value = hex_field(3, 8),
      .received = hex_field(12, 4),
      .damaged = hex_field(17, 2),
      .sent = leds_sent,
  };
  if (last_r.valid) {
    CHECK(r.value != last_r.value, "the same random value twice: %08x",
          r.value);
    LOG_INFO("LED reports since the last R: %d sent, %d received, %d damaged",
             r.sent - last_r.sent, (r.received - last_r.received) & 0xffff,
             (r.damaged - last_r.damaged) & 0xff);
  }
  last_r = r;
}

// Asks once. Returns false for a miss: no answer, or another command's.
static bool ask_once(char command) {
  poll_for(kQuietUsec);
  CHECK(line_len == 0 && !line_done, "digikbd typed without being asked");
  set_leds(kAllLeds, kHoldUsec);
  set_leds(0, kHoldUsec);
  set_leds(command_leds(command), kHoldUsec);
  set_leds(0, 0);

  ibex_timeout_t timeout = ibex_timeout_init(kStartUsec);
  while (line_len == 0 && !line_done) {
    poll_keyboard();
    if (ibex_timeout_check(&timeout)) {
      LOG_WARNING("miss: no answer to %c", command);
      return false;
    }
  }
  timeout = ibex_timeout_init(kTypingUsec);
  while (!line_done) {
    poll_keyboard();
    CHECK(!ibex_timeout_check(&timeout),
          "the answer to %c stopped after %d characters", command, line_len);
  }

  LOG_INFO("%c: %s", command, line);
  bool answered = line_answers(command);
  if (!answered) {
    CHECK(line_answers('A') || line_answers('B') || line_answers('R') ||
              line_answers('V'),
          "wrong text in the answer to %c", command);
    LOG_WARNING("miss: another command's answer to %c", command);
  } else if (command == 'R') {
    random_response();
  }
  line_len = 0;
  line_done = false;
  return answered;
}

// Asks until digikbd answers. Returns the number of misses.
static uint32_t ask(char command) {
  for (uint32_t misses = 0; misses < kMaxTries; ++misses) {
    if (ask_once(command)) {
      return misses;
    }
    if (misses == 1 && command != 'R') {
      // For the counts it logs; a miss here says no more.
      ask_once('R');
    }
  }
  CHECK(false, "no answer to %c in %d tries", command, kMaxTries);
  return kMaxTries;
}

bool test_main(void) {
  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started (hub and HID support)");

  ibex_timeout_t timeout = ibex_timeout_init(kMountUsec);
  while (kbd_addr == 0) {
    poll();
    CHECK(!ibex_timeout_check(&timeout), "timed out: no digikbd mounted");
  }
  tuh_bus_info_t bus_info;
  CHECK(tuh_bus_info_get(kbd_addr, &bus_info), "no bus information");
  LOG_INFO("digikbd mounted (%s speed), %s",
           bus_info.speed == TUSB_SPEED_LOW ? "low" : "full",
           bus_info.hub_addr == 0 ? "on a root port" : "behind a hub");
  CHECK(tuh_hid_receive_report(kbd_addr, kbd_idx),
        "could not start receiving reports");

  warm_up();
  uint32_t misses = ask('R');
  static const char kCommands[] = {'V', 'A', 'B', 'R'};
  for (size_t round = 0; round < kRounds; ++round) {
    for (size_t i = 0; i < sizeof(kCommands); ++i) {
      misses += ask(kCommands[i]);
    }
  }
  LOG_INFO("%d requests answered, %d missed", 1 + kRounds * sizeof(kCommands),
           misses);
  return true;
}
