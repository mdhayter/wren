// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// For the test ROM: a picture that is loaded with a program, to the addresses
// after the flash, goes to the OLED if the OLED is on (hw/wren/fpga_env.bzl
// puts it there). The chip is reset after loading, so nothing is put back here;
// the OLED's supplies outlast the reset (hw/wren/rtl/pin_keeper.sv).
//
// The linker gives the calls of spi_device_cmd_get() to the function here
// (--wrap in this library's BUILD), so that the bootstrap code never sees the
// picture.

#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/api.h"       // Generated.
#include "hw/top/dt/gpio.h"      // Generated.
#include "hw/top/dt/pinmux.h"    // Generated.
#include "hw/top/dt/spi_host.h"  // Generated.
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/dif/dif_gpio.h"
#include "sw/device/lib/dif/dif_pinmux.h"
#include "sw/device/lib/dif/dif_spi_host.h"
#include "sw/device/lib/runtime/hart.h"
#include "sw/device/silicon_creator/lib/drivers/spi_device.h"
#include "sw/device/silicon_creator/lib/error.h"

#include "hw/top/flash_ctrl_regs.h"  // Generated.

enum {
  // As in hw/wren/fpga_env.bzl: right after the flash
  kPictureAddress = 0x10000,
  kPictureSize = 128 * 32 / 8,
  kSpiHz = 6250000,
  kChunk = 64,  // bytes: fits in spi_host's FIFOs
  // As in hw/wren/sw/lib/oled.c
  kGpioData = 25,
  kGpioReset = 26,
  kGpioVdd = 27,
  kGpioVbat = 28,
};

static_assert(kPictureAddress == FLASH_CTRL_PARAM_BYTES_PER_BANK *
                                     FLASH_CTRL_PARAM_REG_NUM_BANKS,
              "The picture must come right after the flash");

static const struct {
  dif_gpio_pin_t pin;
  dt_gpio_periph_io_t io;
  dt_pad_t pad;
  bool level;  // the supplies stay on
} kGpios[] = {
    {kGpioData, kDtGpioPeriphIoGpio25, kDtPadIoa0, true},
    {kGpioReset, kDtGpioPeriphIoGpio26, kDtPadIoa1, true},
    {kGpioVdd, kDtGpioPeriphIoGpio27, kDtPadIoa2, false},
    {kGpioVbat, kDtGpioPeriphIoGpio28, kDtPadIoa4, false},
};

static dif_gpio_t gpio;
static dif_spi_host_t spi;
static bool on;

#define TRY_DIF(expr)       \
  do {                      \
    if ((expr) != kDifOk) { \
      return kErrorUnknown; \
    }                       \
  } while (false)

static rom_error_t send(bool data, const uint8_t *bytes, size_t length) {
  TRY_DIF(dif_spi_host_wait_until_idle(&spi));
  TRY_DIF(dif_gpio_write(&gpio, kGpioData, data));
  while (length > 0) {
    size_t n = length < kChunk ? length : kChunk;
    dif_spi_host_segment_t segment = {
        .type = kDifSpiHostSegmentTypeTx,
        .tx = {.width = kDifSpiHostWidthStandard, .buf = bytes, .length = n},
    };
    TRY_DIF(dif_spi_host_transaction(&spi, 0, &segment, 1));
    bytes += n;
    length -= n;
  }
  TRY_DIF(dif_spi_host_wait_until_idle(&spi));
  return kErrorOk;
}

static rom_error_t start(void) {
  // Only where to write. The program that turned the OLED on has set up the
  // rest, and a reset of the controller would leave the OLED dark for a while.
  // So if a reset stopped that program in the middle of a byte, the pictures
  // are shifted until a program calls oled_on() again. Not seen so far.
  static const uint8_t kWholeScreen[] = {
      0x20, 0x00,                   // write along the rows, page after page
      0x21, 0,    127, 0x22, 0, 3,  // all columns and pages
  };
  dif_pinmux_t pinmux;
  TRY_DIF(dif_pinmux_init_from_dt(kDtPinmuxAon, &pinmux));
  TRY_DIF(dif_gpio_init_from_dt(kDtGpio, &gpio));
  TRY_DIF(dif_pinmux_mio_select_input(
      &pinmux, dt_gpio_periph_io(kDtGpio, kDtGpioPeriphIoGpio28), kDtPadIoa4));
  busy_spin_micros(1);
  bool vbat_off;
  TRY_DIF(dif_gpio_read(&gpio, kGpioVbat, &vbat_off));
  on = !vbat_off;
  if (!on) {
    return kErrorOk;
  }

  TRY_DIF(dif_spi_host_init_from_dt(kDtSpiHost1, &spi));
  uint32_t clock =
      dt_clock_frequency(dt_spi_host_clock(kDtSpiHost1, kDtSpiHostClockClk));
  TRY_DIF(dif_spi_host_configure(
      &spi, (dif_spi_host_config_t){.spi_clock = kSpiHz,
                                    .peripheral_clock_freq_hz = clock}));
  TRY_DIF(dif_spi_host_output_set_enabled(&spi, true));
  for (size_t i = 0; i < ARRAYSIZE(kGpios); ++i) {
    TRY_DIF(dif_gpio_write(&gpio, kGpios[i].pin, kGpios[i].level));
    TRY_DIF(
        dif_gpio_output_set_enabled(&gpio, kGpios[i].pin, kDifToggleEnabled));
    TRY_DIF(dif_pinmux_mio_select_output(
        &pinmux, kGpios[i].pad, dt_gpio_periph_io(kDtGpio, kGpios[i].io)));
  }
  TRY_DIF(dif_pinmux_mio_select_output(
      &pinmux, kDtPadIoa3,
      dt_spi_host_periph_io(kDtSpiHost1, kDtSpiHostPeriphIoSck)));
  TRY_DIF(dif_pinmux_mio_select_output(
      &pinmux, kDtPadIoa5,
      dt_spi_host_periph_io(kDtSpiHost1, kDtSpiHostPeriphIoSd0)));

  return send(false, kWholeScreen, sizeof(kWholeScreen));
}

static rom_error_t show(uint32_t offset, const uint8_t *data, size_t length) {
  static const uint8_t kDisplayOn[] = {0xaf};
  if (offset == 0) {
    HARDENED_RETURN_IF_ERROR(start());
  }
  if (!on) {
    return kErrorOk;
  }
  HARDENED_RETURN_IF_ERROR(send(true, data, length));
  if (offset + length == kPictureSize) {
    return send(false, kDisplayOn, sizeof(kDisplayOn));
  }
  return kErrorOk;
}

// The names that --wrap asks for.
rom_error_t __real_spi_device_cmd_get(spi_device_cmd_t *cmd, bool blocking);
rom_error_t __wrap_spi_device_cmd_get(spi_device_cmd_t *cmd, bool blocking);

rom_error_t __wrap_spi_device_cmd_get(spi_device_cmd_t *cmd, bool blocking) {
  while (true) {
    HARDENED_RETURN_IF_ERROR(__real_spi_device_cmd_get(cmd, blocking));
    if (cmd->opcode != kSpiDeviceOpcodePageProgram ||
        cmd->address < kPictureAddress ||
        cmd->address - kPictureAddress + cmd->payload_byte_count >
            kPictureSize) {
      return kErrorOk;
    }
    // Without a picture the program can still run, so an error doesn't matter.
    OT_DISCARD(show(cmd->address - kPictureAddress, cmd->payload,
                    cmd->payload_byte_count));
    spi_device_flash_status_clear();
  }
}
