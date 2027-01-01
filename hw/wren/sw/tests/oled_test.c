// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// A wren on the board's OLED, with the top's name, its core, the test's name
// and the core's clock, through spi_host1.
// The display is write-only, so the test can't see the picture: compare the
// board with the picture on the console. The test checks the core's clock, and
// that every byte sent also appears on the data pad.
// The picture stays until the next reset.

#include "hw/wren/sw/lib/oled.h"

#include <stdbool.h>
#include <stdint.h>

#include "hw/wren/sw/lib/core_clock.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

OTTF_DEFINE_TEST_CONFIG();

bool test_main(void) {
  core_clock_init();
  oled_init();

  LOG_INFO("%s, %s", kOledTop, kOledCore);
  uint32_t core_khz = core_clock_measure_khz();
  oled_on();
  oled_draw_labels(/*wren_right=*/false, core_khz, "oled_test");
  oled_draw_wren(/*column=*/0, /*row=*/0, kOledPoseStand,
                 /*faces_left=*/false);
  oled_show();
  oled_print();
  return true;
}
