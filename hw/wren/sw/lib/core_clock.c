// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "hw/wren/sw/lib/core_clock.h"

#include <stddef.h>

#include "hw/top/dt/rv_timer.h"  // Generated.
#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/csr.h"
#include "sw/device/lib/base/math.h"
#include "sw/device/lib/dif/dif_rv_timer.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"

static dif_rv_timer_t timer;

void core_clock_init(void) {
  CHECK_DIF_OK(dif_rv_timer_init_from_dt(kDtRvTimer, &timer));
  CHECK_DIF_OK(dif_rv_timer_reset(&timer));
  CHECK_DIF_OK(dif_rv_timer_set_tick_params(
      &timer, 0, (dif_rv_timer_tick_params_t){.prescale = 0, .tick_step = 1}));
  CHECK_DIF_OK(dif_rv_timer_counter_set_enabled(&timer, 0, kDifToggleEnabled));
}

uint32_t core_clock_uptime_seconds(void) {
  uint64_t ticks;
  CHECK_DIF_OK(dif_rv_timer_counter_read(&timer, 0, &ticks));
  return (uint32_t)udiv64_slow(ticks, kClockFreqPeripheralHz, NULL);
}

uint32_t core_clock_measure_khz(void) {
  uint32_t timer_khz = (uint32_t)kClockFreqPeripheralHz / 1000;
  uint64_t start, now;
  uint32_t start_cycles, now_cycles;
  CHECK_DIF_OK(dif_rv_timer_counter_read(&timer, 0, &start));
  CSR_READ(CSR_REG_MCYCLE, &start_cycles);
  do {
    CHECK_DIF_OK(dif_rv_timer_counter_read(&timer, 0, &now));
    CSR_READ(CSR_REG_MCYCLE, &now_cycles);
  } while (now - start < 100 * timer_khz);
  uint32_t ticks = (uint32_t)(now - start);
  uint32_t khz = (now_cycles - start_cycles) / (ticks / timer_khz);

  uint32_t built_khz = (uint32_t)kClockFreqCpuHz / 1000;
  LOG_INFO("The core's clock: %u kHz, built for %u kHz", khz, built_khz);
  uint32_t error = khz > built_khz ? khz - built_khz : built_khz - khz;
  CHECK(error <= built_khz / 100, "the core's clock is wrong");
  return khz;
}
