// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "hw/wren/sw/lib/hdc1080.h"

#include <stddef.h>

#include "hw/top/dt/api.h"     // Generated.
#include "hw/top/dt/i2c.h"     // Generated.
#include "hw/top/dt/pinmux.h"  // Generated.
#include "sw/device/lib/dif/dif_i2c.h"
#include "sw/device/lib/dif/dif_pinmux.h"
#include "sw/device/lib/runtime/hart.h"
#include "sw/device/lib/testing/i2c_testutils.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_pinout.h"

enum {
  kDeviceAddr = 0x40,
  kTemperatureReg = 0x00,
  kManufacturerIdReg = 0xfe,
  kManufacturerId = 0x5449,
  // The device measures temperature and humidity, 6.5 ms each at most.
  kMeasureMicros = 20 * 1000,
  // A transfer takes less than 1 ms.
  kTransferMillis = 5,
};

static dif_i2c_t i2c;

void hdc1080_init(void) {
  dif_pinmux_t pinmux;
  CHECK_DIF_OK(dif_pinmux_init_from_dt(kDtPinmuxAon, &pinmux));
  CHECK_DIF_OK(dif_i2c_init_from_dt(kTestPinoutPmodI2c, &i2c));
  CHECK_STATUS_OK(i2c_testutils_select_pinmux(
      &pinmux, (uint8_t)kTestPinoutPmodI2c, I2cPinmuxPlatformIdCw310Pmod));
  CHECK_STATUS_OK(i2c_testutils_set_speed(&i2c, kDifI2cSpeedStandard,
                                          /*sda_rise_nanos=*/400,
                                          /*sda_fall_nanos=*/110));
}

// Forgets what is left of an earlier transfer.
static void restart_host(void) {
  dif_i2c_controller_halt_events_t events;
  CHECK_DIF_OK(dif_i2c_host_set_enabled(&i2c, kDifToggleDisabled));
  CHECK_DIF_OK(dif_i2c_reset_fmt_fifo(&i2c));
  CHECK_DIF_OK(dif_i2c_reset_rx_fifo(&i2c));
  CHECK_DIF_OK(dif_i2c_get_controller_halt_events(&i2c, &events));
  CHECK_DIF_OK(dif_i2c_clear_controller_halt_events(&i2c, events));
  CHECK_DIF_OK(dif_i2c_host_set_enabled(&i2c, kDifToggleEnabled));
}

// Whether the transfer ended well. i2c_testutils_read() would wait forever for
// the bytes of a transfer that failed.
static bool transfer_done(void) {
  for (size_t i = 0; i < kTransferMillis; ++i) {
    busy_spin_micros(1000);
    dif_i2c_status_t status;
    dif_i2c_controller_halt_events_t events;
    CHECK_DIF_OK(dif_i2c_get_status(&i2c, &status));
    CHECK_DIF_OK(dif_i2c_get_controller_halt_events(&i2c, &events));
    if (events.nack_received || events.unhandled_nack_timeout ||
        events.bus_timeout || events.arbitration_lost) {
      return false;
    }
    if (status.fmt_fifo_empty && status.host_idle) {
      return true;
    }
  }
  return false;
}

static bool read_register(uint8_t reg, uint16_t *value) {
  static const dif_i2c_fmt_flags_t kStart = {.start = true};
  static const dif_i2c_fmt_flags_t kStop = {.stop = true};
  static const dif_i2c_fmt_flags_t kReadStop = {.read = true, .stop = true};
  uint8_t bytes[2];

  restart_host();
  CHECK_DIF_OK(dif_i2c_write_byte_raw(&i2c, kDeviceAddr << 1, kStart));
  CHECK_DIF_OK(dif_i2c_write_byte_raw(&i2c, reg, kStop));
  if (!transfer_done()) {
    return false;
  }
  if (reg == kTemperatureReg) {
    busy_spin_micros(kMeasureMicros);
  }
  CHECK_DIF_OK(dif_i2c_write_byte_raw(&i2c, kDeviceAddr << 1 | 1, kStart));
  CHECK_DIF_OK(dif_i2c_write_byte_raw(&i2c, sizeof(bytes), kReadStop));
  dif_i2c_level_t received;
  if (!transfer_done()) {
    return false;
  }
  CHECK_DIF_OK(dif_i2c_get_fifo_levels(&i2c, NULL, &received, NULL, NULL));
  if (received != sizeof(bytes)) {
    return false;
  }
  CHECK_DIF_OK(dif_i2c_read_bytes(&i2c, sizeof(bytes), bytes));
  *value = (uint16_t)(bytes[0] << 8 | bytes[1]);
  return true;
}

bool hdc1080_read_temperature(int32_t *tenths_c) {
  uint16_t id, raw;
  if (!read_register(kManufacturerIdReg, &id) || id != kManufacturerId ||
      !read_register(kTemperatureReg, &raw)) {
    return false;
  }
  // From the data sheet: -40 + 165 * raw / 2^16 degrees.
  *tenths_c = -400 + (int32_t)((1650u * raw + (1u << 15)) >> 16);
  return true;
}
