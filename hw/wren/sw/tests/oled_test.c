// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// A wren on the board's OLED (128x32 pixels, SSD1306 controller), with the
// top's name, its core and the core's clock, through spi_host1.
// The display is write-only, so the test can't see the picture: compare the
// board with the picture on the console. The test checks the core's clock, and
// that every byte sent also appears on the data pad, which the pin multiplexer
// gives back to spi_host1's SD1.
// The picture stays until the next reset.

#include <stdbool.h>
#include <stdint.h>

#include "hw/top/dt/api.h"       // Generated.
#include "hw/top/dt/gpio.h"      // Generated.
#include "hw/top/dt/pinmux.h"    // Generated.
#include "hw/top/dt/rv_timer.h"  // Generated.
#include "hw/top/dt/spi_host.h"  // Generated.
#include "sw/device/lib/arch/device.h"
#include "sw/device/lib/base/csr.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/memory.h"
#include "sw/device/lib/dif/dif_gpio.h"
#include "sw/device/lib/dif/dif_pinmux.h"
#include "sw/device/lib/dif/dif_rv_timer.h"
#include "sw/device/lib/dif/dif_spi_host.h"
#include "sw/device/lib/runtime/hart.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/runtime/print.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

OTTF_DEFINE_TEST_CONFIG();

enum {
  kWidth = 128,
  kPages = 4,  // of 8 rows; a byte is 8 pixels of a column, bit 0 at the top
  kHeight = 8 * kPages,
  kLetterWidth = 6,
  kLetterHeight = 10,
  // At most 10 MHz for the display. This one is exact with spi_host1's clock
  // on both boards, 12.5 and 25 MHz.
  kSpiHz = 6250000,
  kChunk = 64,  // bytes: fits in spi_host's FIFOs
};

// The GPIOs that control the display. All but kGpioData are active low.
enum {
  kGpioData = 25,  // 1: data, 0: commands
  kGpioReset = 26,
  kGpioVdd = 27,   // the controller's supply
  kGpioVbat = 28,  // the panel's supply
};

static const struct {
  dif_gpio_pin_t pin;
  dt_gpio_periph_io_t io;
  dt_pad_t pad;
} kGpios[] = {
    {.pin = kGpioData, .io = kDtGpioPeriphIoGpio25, .pad = kDtPadIoa0},
    {.pin = kGpioReset, .io = kDtGpioPeriphIoGpio26, .pad = kDtPadIoa1},
    {.pin = kGpioVdd, .io = kDtGpioPeriphIoGpio27, .pad = kDtPadIoa2},
    {.pin = kGpioVbat, .io = kDtGpioPeriphIoGpio28, .pad = kDtPadIoa4},
};
static const dt_pad_t kSckPad = kDtPadIoa3;
static const dt_pad_t kDataPad = kDtPadIoa5;

// From the build: the core's ID registers can't tell Kudu from Ibex.
#define STRINGIFY(x) #x
#define STRING(x) STRINGIFY(x)
static const char kTop[] = STRING(WREN_TOP);
static const char kCore[] = STRING(WREN_CORE);

// A row each, bit 0 at the left.
static const uint32_t kWren[32] = {
    0x00000000, 0x00000038, 0x0000003e, 0x0000003e, 0x0000000c, 0x003e007c,
    0x007f00fc, 0x00ff80fc, 0x11ffc038, 0x0fcfc1d8, 0x03cffff8, 0x01fffff8,
    0x01fffff0, 0x00fffff0, 0x00fffff0, 0x007ffff8, 0x007fffb8, 0x007fff38,
    0x003ffe78, 0x003ffcf8, 0x003f01f8, 0x001ffff0, 0x000fffe0, 0x0007ffc0,
    0x0003ff80, 0x0000fe00, 0x00008800, 0x00019800, 0x00011000, 0x00011000,
    0x000ffc00, 0x00000000,
};

// Drawn for this test, not taken from another font.
// Only the letters that are needed: 10 pixels a column, bit 0 at the top and
// the last two below the line.
static const uint16_t kFont[128][kLetterWidth] = {
    ['.'] = {0x0c0, 0x0c0, 0x000, 0x000, 0x000, 0x000},
    ['0'] = {0x07e, 0x0a1, 0x091, 0x089, 0x085, 0x07e},
    ['1'] = {0x000, 0x082, 0x0ff, 0x080, 0x000, 0x000},
    ['2'] = {0x082, 0x0c1, 0x0a1, 0x091, 0x089, 0x086},
    ['3'] = {0x042, 0x081, 0x089, 0x089, 0x089, 0x076},
    ['4'] = {0x030, 0x028, 0x024, 0x022, 0x0ff, 0x020},
    ['5'] = {0x047, 0x085, 0x085, 0x085, 0x085, 0x079},
    ['6'] = {0x07c, 0x092, 0x089, 0x089, 0x089, 0x070},
    ['7'] = {0x001, 0x001, 0x0c1, 0x031, 0x00d, 0x003},
    ['8'] = {0x076, 0x089, 0x089, 0x089, 0x089, 0x076},
    ['9'] = {0x00e, 0x091, 0x091, 0x091, 0x049, 0x03e},
    ['H'] = {0x0ff, 0x008, 0x008, 0x008, 0x008, 0x0ff},
    ['I'] = {0x000, 0x081, 0x0ff, 0x081, 0x000, 0x000},
    ['K'] = {0x0ff, 0x008, 0x008, 0x014, 0x022, 0x0c1},
    ['M'] = {0x0ff, 0x002, 0x00c, 0x00c, 0x002, 0x0ff},
    ['R'] = {0x0ff, 0x009, 0x009, 0x019, 0x029, 0x0c6},
    ['V'] = {0x00f, 0x030, 0x0c0, 0x0c0, 0x030, 0x00f},
    ['_'] = {0x100, 0x100, 0x100, 0x100, 0x100, 0x100},
    ['a'] = {0x060, 0x094, 0x094, 0x094, 0x054, 0x0f8},
    ['b'] = {0x0ff, 0x048, 0x084, 0x084, 0x084, 0x078},
    ['c'] = {0x078, 0x084, 0x084, 0x084, 0x084, 0x048},
    ['d'] = {0x078, 0x084, 0x084, 0x084, 0x048, 0x0ff},
    ['e'] = {0x078, 0x094, 0x094, 0x094, 0x094, 0x058},
    ['g'] = {0x078, 0x284, 0x284, 0x284, 0x248, 0x1fc},
    ['i'] = {0x000, 0x084, 0x0fd, 0x080, 0x000, 0x000},
    ['l'] = {0x000, 0x081, 0x0ff, 0x080, 0x000, 0x000},
    ['n'] = {0x0fc, 0x008, 0x004, 0x004, 0x004, 0x0f8},
    ['o'] = {0x078, 0x084, 0x084, 0x084, 0x084, 0x078},
    ['r'] = {0x0fc, 0x008, 0x004, 0x004, 0x004, 0x008},
    ['s'] = {0x048, 0x094, 0x094, 0x094, 0x094, 0x064},
    ['t'] = {0x004, 0x004, 0x07f, 0x084, 0x084, 0x040},
    ['u'] = {0x07c, 0x080, 0x080, 0x080, 0x040, 0x0fc},
    ['v'] = {0x01c, 0x060, 0x080, 0x080, 0x060, 0x01c},
    ['w'] = {0x07c, 0x080, 0x070, 0x070, 0x080, 0x07c},
    ['x'] = {0x084, 0x048, 0x030, 0x030, 0x048, 0x084},
    ['z'] = {0x084, 0x0c4, 0x0a4, 0x094, 0x08c, 0x084},
};

static dif_gpio_t gpio;
static dif_spi_host_t spi;
static uint8_t frame[kPages * kWidth];

// Sends bytes and checks that each one was on the data pad.
static void send(bool data, const uint8_t *bytes, size_t length) {
  // The display is always selected and takes this pin with a byte's last bit,
  // so change it only between transfers.
  CHECK_DIF_OK(dif_spi_host_wait_until_idle(&spi));
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioData, data));
  while (length > 0) {
    size_t n = length < kChunk ? length : kChunk;
    uint8_t seen[kChunk];
    memset(seen, 0, sizeof(seen));
    dif_spi_host_segment_t segment = {
        .type = kDifSpiHostSegmentTypeBidirectional,
        .bidir = {.width = kDifSpiHostWidthStandard,
                  .txbuf = bytes,
                  .rxbuf = seen,
                  .length = n},
    };
    CHECK_DIF_OK(dif_spi_host_transaction(&spi, 0, &segment, 1));
    CHECK_ARRAYS_EQ(seen, bytes, n);
    bytes += n;
    length -= n;
  }
  CHECK_DIF_OK(dif_spi_host_wait_until_idle(&spi));
  dif_spi_host_errors_t errors;
  CHECK_DIF_OK(dif_spi_host_get_error(&spi, &errors));
  CHECK(errors == 0, "spi_host error 0x%x", errors);
}

static void init_io(void) {
  dif_pinmux_t pinmux;
  CHECK_DIF_OK(dif_pinmux_init_from_dt(kDtPinmuxAon, &pinmux));
  CHECK_DIF_OK(dif_gpio_init_from_dt(kDtGpio, &gpio));
  CHECK_DIF_OK(dif_spi_host_init_from_dt(kDtSpiHost1, &spi));

  uint32_t clock =
      dt_clock_frequency(dt_spi_host_clock(kDtSpiHost1, kDtSpiHostClockClk));
  CHECK_DIF_OK(dif_spi_host_configure(
      &spi, (dif_spi_host_config_t){.spi_clock = kSpiHz,
                                    .peripheral_clock_freq_hz = clock}));
  CHECK_DIF_OK(dif_spi_host_output_set_enabled(&spi, true));

  // Everything off before the pads are driven.
  for (size_t i = 0; i < ARRAYSIZE(kGpios); ++i) {
    CHECK_DIF_OK(dif_gpio_write(&gpio, kGpios[i].pin, true));
    CHECK_DIF_OK(
        dif_gpio_output_set_enabled(&gpio, kGpios[i].pin, kDifToggleEnabled));
    CHECK_DIF_OK(dif_pinmux_mio_select_output(
        &pinmux, kGpios[i].pad, dt_gpio_periph_io(kDtGpio, kGpios[i].io)));
  }
  CHECK_DIF_OK(dif_pinmux_mio_select_output(
      &pinmux, kSckPad,
      dt_spi_host_periph_io(kDtSpiHost1, kDtSpiHostPeriphIoSck)));
  CHECK_DIF_OK(dif_pinmux_mio_select_output(
      &pinmux, kDataPad,
      dt_spi_host_periph_io(kDtSpiHost1, kDtSpiHostPeriphIoSd0)));
  CHECK_DIF_OK(dif_pinmux_mio_select_input(
      &pinmux, dt_spi_host_periph_io(kDtSpiHost1, kDtSpiHostPeriphIoSd1),
      kDataPad));
}

// The commands are those of Digilent's demos for the two boards, plus:
// - the number of rows: with 64, the default, the picture is dimmer
// - the write window: without it a second picture lands in memory not shown
static void init_display(void) {
  static const uint8_t kSetup[] = {
      0x8d, 0x14,  // charge pump on
      0xd9, 0xf1,  // pre-charge period
      0x81, 0x0f,  // contrast
      0xa0, 0xc0,  // column 0 left, row 0 at the top
      0xa8, 0x1f,  // 32 rows
      0xda, 0x00,  // rows wired in sequence
      0x20, 0x00,  // write along the rows, page after page
      0x21, 0,    kWidth - 1, 0x22, 0, kPages - 1,
  };
  static const uint8_t kDisplayOn[] = {0xaf};

  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioVdd, false));
  busy_spin_micros(1000);
  // After the pads are set up: an extra clock edge would shift all bytes.
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioReset, false));
  busy_spin_micros(1000);
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioReset, true));
  busy_spin_micros(1000);

  send(false, kSetup, sizeof(kSetup));
  send(true, frame, sizeof(frame));  // still all 0
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioVbat, false));
  busy_spin_micros(100 * 1000);
  send(false, kDisplayOn, sizeof(kDisplayOn));
}

// The core's clock in kHz, measured for 0.1 s against rv_timer, whose clock is
// a different one.
static uint32_t measure_core_khz(void) {
  dif_rv_timer_t timer;
  CHECK_DIF_OK(dif_rv_timer_init_from_dt(kDtRvTimer, &timer));
  CHECK_DIF_OK(dif_rv_timer_reset(&timer));
  CHECK_DIF_OK(dif_rv_timer_set_tick_params(
      &timer, 0, (dif_rv_timer_tick_params_t){.prescale = 0, .tick_step = 1}));
  CHECK_DIF_OK(dif_rv_timer_counter_set_enabled(&timer, 0, kDifToggleEnabled));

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
  return (now_cycles - start_cycles) / (ticks / timer_khz);
}

static void set_pixel(size_t x, size_t y) {
  CHECK(x < kWidth && y < kHeight);
  frame[y / 8 * kWidth + x] |= (uint8_t)(1u << (y % 8));
}

// The space that a letter takes, with the gap after it.
static size_t advance(char letter) {
  return letter == '.' ? 3 : kLetterWidth + 1;
}

static void draw_text(size_t x, size_t y, const char *text) {
  for (; *text != '\0'; ++text) {
    CHECK((uint8_t)*text < ARRAYSIZE(kFont));
    const uint16_t *columns = kFont[(uint8_t)*text];
    // Every letter has a pixel in one of its first two columns.
    CHECK((columns[0] | columns[1]) != 0, "no '%c' in the font", *text);
    for (size_t dx = 0; dx < kLetterWidth; ++dx) {
      for (size_t dy = 0; dy < kLetterHeight; ++dy) {
        if (columns[dx] >> dy & 1) {
          set_pixel(x + dx, y + dy);
        }
      }
    }
    x += advance(*text);
  }
}

// Ends at the right edge.
static void draw_text_right(size_t y, const char *text) {
  size_t x = kWidth + 1;
  for (const char *c = text; *c != '\0'; ++c) {
    x -= advance(*c);
  }
  draw_text(x, y, text);
}

static void draw_picture(uint32_t core_khz) {
  for (size_t y = 0; y < ARRAYSIZE(kWren); ++y) {
    for (size_t x = 0; x < 32; ++x) {
      if (kWren[y] >> x & 1) {
        set_pixel(x, y);
      }
    }
  }
  char clock[] = "00.0";
  uint32_t tenths_mhz = (core_khz + 50) / 100;
  CHECK(tenths_mhz < 1000, "%u kHz has too many digits", core_khz);
  clock[0] = (char)('0' + tenths_mhz / 100);
  clock[1] = (char)('0' + tenths_mhz / 10 % 10);
  clock[3] = (char)('0' + tenths_mhz % 10);
  draw_text(32, 0, kTop);
  draw_text(32, 11, kCore);
  draw_text(32, 22, "oled_test");
  draw_text_right(0, clock);
  draw_text_right(11, "MHz");
}

static void print_picture(void) {
  for (size_t y = 0; y < kHeight; ++y) {
    char line[kWidth + 1];
    for (size_t x = 0; x < kWidth; ++x) {
      line[x] = frame[y / 8 * kWidth + x] >> (y % 8) & 1 ? '#' : '.';
    }
    line[kWidth] = '\0';
    base_printf("%s\r\n", line);
  }
}

bool test_main(void) {
  init_io();
  init_display();

  uint32_t khz = measure_core_khz();
  uint32_t built_khz = (uint32_t)kClockFreqCpuHz / 1000;
  LOG_INFO("%s, %s: %u kHz, built for %u kHz", kTop, kCore, khz, built_khz);
  draw_picture(khz);
  send(true, frame, sizeof(frame));
  print_picture();

  uint32_t error = khz > built_khz ? khz - built_khz : built_khz - khz;
  CHECK(error <= built_khz / 100, "the core's clock is wrong");
  return true;
}
