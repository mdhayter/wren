// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Runs until the next reset: a wren on the board's OLED, with the top's name,
// its core, the core's clock and the time since the start. With a PmodHYGRO,
// the time and the temperature take turns.
// It flicks its tail, blinks, and every minute hops to the other side of the
// display, where the text makes room for it. So most pixels get a rest.
//
// After 10 minutes the display goes off. Any of the board's push buttons turns
// it on again; while it is on, a button makes the wren hop across at once.
//
// The program says PASS after its first crossing and carries on. What it checks
// is what the OLED's library does: the bytes sent, and the core's clock.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/api.h"     // Generated.
#include "hw/top/dt/gpio.h"    // Generated.
#include "hw/top/dt/pinmux.h"  // Generated.
#include "hw/wren/sw/lib/core_clock.h"
#include "hw/wren/sw/lib/hdc1080.h"
#include "hw/wren/sw/lib/oled.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/dif/dif_gpio.h"
#include "sw/device/lib/dif/dif_pinmux.h"
#include "sw/device/lib/runtime/hart.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/runtime/print.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

OTTF_DEFINE_TEST_CONFIG();

enum {
  kCrossSeconds = 60,
  kOffSeconds = 10 * 60,
  kLineSeconds = 5,
  kHops = 10,
  kHopColumns = 10,
  // The push buttons are GPIO 16 to 20, 1 while pressed.
  kFirstButton = 16,
  kButtons = 5,
};

static const dt_pad_t kButtonPads[kButtons] = {
    kDtPadIoa7, kDtPadIoa8, kDtPadIob9, kDtPadIob10, kDtPadIoc6};

static dif_gpio_t gpio;
static uint32_t core_khz;
static bool wren_right;
static bool have_temperature;
static int32_t temperature_tenths_c;

static void init_buttons(void) {
  dif_pinmux_t pinmux;
  CHECK_DIF_OK(dif_pinmux_init_from_dt(kDtPinmuxAon, &pinmux));
  CHECK_DIF_OK(dif_gpio_init_from_dt(kDtGpio, &gpio));
  for (uint32_t i = 0; i < kButtons; ++i) {
    dt_gpio_periph_io_t io =
        (dt_gpio_periph_io_t)(kDtGpioPeriphIoGpio0 + kFirstButton + i);
    CHECK_DIF_OK(dif_pinmux_mio_select_input(
        &pinmux, dt_gpio_periph_io(kDtGpio, io), kButtonPads[i]));
  }
}

static bool button_pressed(void) {
  dif_gpio_state_t state;
  CHECK_DIF_OK(dif_gpio_read_all(&gpio, &state));
  return (state >> kFirstButton & ((1u << kButtons) - 1)) != 0;
}

static void read_temperature(void) {
  // The font has no minus sign.
  have_temperature = hdc1080_read_temperature(&temperature_tenths_c) &&
                     temperature_tenths_c >= 0;
}

static void draw_labels(bool right) {
  uint32_t seconds = core_clock_uptime_seconds();
  char line[16] = {0};  // base_snprintf() doesn't end the text with a 0.
  if (have_temperature && seconds / kLineSeconds % 2 == 1) {
    base_snprintf(line, sizeof(line) - 1, "%d.%d C", temperature_tenths_c / 10,
                  temperature_tenths_c % 10);
  } else {
    base_snprintf(line, sizeof(line) - 1, "up %u:%02u:%02u", seconds / 3600,
                  seconds / 60 % 60, seconds % 60);
  }
  oled_draw_labels(right, core_khz, line);
}

// The wren on its side of the display, facing the text.
static void show_wren(oled_pose_t pose, uint32_t millis) {
  oled_clear();
  draw_labels(wren_right);
  oled_draw_wren(wren_right ? 96 : 0, 0, pose, wren_right);
  oled_show();
  busy_spin_micros(millis * 1000);
}

// On the way to the other side. The text is still in its old place ahead of the
// wren, and already in its new place behind it.
static void show_crossing(int32_t columns, oled_pose_t pose, uint32_t millis) {
  int32_t wren = wren_right ? 96 - columns : columns;
  oled_clear();
  if (wren_right) {
    oled_clip(0, wren + 3);
    draw_labels(true);
    oled_clip(wren + 34, kOledWidth);
    draw_labels(false);
  } else {
    oled_clip(wren + 29, kOledWidth);
    draw_labels(false);
    oled_clip(0, wren - 2);
    draw_labels(true);
  }
  oled_clip(0, kOledWidth);
  oled_draw_wren(wren, pose == kOledPoseHop ? -1 : 0, pose, wren_right);
  oled_show();
  busy_spin_micros(millis * 1000);
}

static void cross(void) {
  static const int32_t kInAir[] = {4, 8, 10};
  for (int32_t hop = 0; hop < kHops; ++hop) {
    int32_t start = hop * kHopColumns;
    for (size_t i = 0; i < ARRAYSIZE(kInAir); ++i) {
      show_crossing(start + kInAir[i], kOledPoseHop, 60);
    }
    show_crossing(start + kHopColumns, kOledPoseStand, 260);
  }
  wren_right = !wren_right;
  show_wren(kOledPoseStand, 500);
}

static void flick_tail(void) {
  for (size_t i = 0; i < 2; ++i) {
    show_wren(kOledPoseFlick, 150);
    show_wren(kOledPoseStand, 150);
  }
}

static void wait_for_release(void) {
  while (button_pressed()) {
    busy_spin_micros(10 * 1000);
  }
}

bool test_main(void) {
  core_clock_init();
  oled_init();
  init_buttons();
  hdc1080_init();
  LOG_INFO("%s, %s", kOledTop, kOledCore);
  core_khz = core_clock_measure_khz();
  read_temperature();
  if (have_temperature) {
    LOG_INFO("PmodHYGRO: %d.%d C", temperature_tenths_c / 10,
             temperature_tenths_c % 10);
  } else {
    LOG_INFO("No PmodHYGRO");
  }
  oled_on();

  show_wren(kOledPoseStand, 1000);
  oled_print();
  flick_tail();
  show_wren(kOledPoseBlink, 150);
  cross();
  oled_print();
  // The host's program stops here, and leaves this one running.
  LOG_INFO("PASS! Running until the next reset");

  uint32_t on_since = core_clock_uptime_seconds();
  uint32_t crossed = on_since;
  uint32_t shown = on_since;
  while (true) {
    busy_spin_micros(10 * 1000);
    uint32_t now = core_clock_uptime_seconds();
    bool pressed = button_pressed();
    if (!pressed && now - on_since >= kOffSeconds) {
      oled_off();
      while (!button_pressed()) {
        busy_spin_micros(10 * 1000);
      }
      oled_on();
      read_temperature();
      show_wren(kOledPoseStand, 0);
      wait_for_release();
      on_since = crossed = shown = core_clock_uptime_seconds();
    } else if (pressed || now - crossed >= kCrossSeconds) {
      cross();
      if (pressed) {
        wait_for_release();
        on_since = core_clock_uptime_seconds();
      }
      crossed = shown = core_clock_uptime_seconds();
    } else if (now != shown) {
      shown = now;
      if (now % kLineSeconds == 0) {
        read_temperature();
      }
      show_wren(kOledPoseStand, 0);
      if (now % 15 == 0) {
        flick_tail();
      } else if (now % 5 == 0) {
        show_wren(kOledPoseBlink, 150);
        show_wren(kOledPoseStand, 0);
      }
    }
  }
}
