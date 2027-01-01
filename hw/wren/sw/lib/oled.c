// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "hw/wren/sw/lib/oled.h"

#include "hw/top/dt/api.h"       // Generated.
#include "hw/top/dt/gpio.h"      // Generated.
#include "hw/top/dt/pinmux.h"    // Generated.
#include "hw/top/dt/spi_host.h"  // Generated.
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/memory.h"
#include "sw/device/lib/dif/dif_gpio.h"
#include "sw/device/lib/dif/dif_pinmux.h"
#include "sw/device/lib/dif/dif_spi_host.h"
#include "sw/device/lib/runtime/hart.h"
#include "sw/device/lib/runtime/print.h"
#include "sw/device/lib/testing/test_framework/check.h"

enum {
  kPages = kOledHeight / 8,  // a byte is 8 pixels of a column, bit 0 at the top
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
const char kOledTop[] = STRING(WREN_TOP);
const char kOledCore[] = STRING(WREN_CORE);

// A row each, bit 0 at the left.
static const uint32_t kWren[][32] = {
    [kOledPoseStand] = {0x00000000, 0x00000038, 0x0000003e, 0x0000003e,
                        0x0000000c, 0x003e007c, 0x007f00fc, 0x00ff80fc,
                        0x11ffc038, 0x0fcfc1d8, 0x03cffff8, 0x01fffff8,
                        0x01fffff0, 0x00fffff0, 0x00fffff0, 0x007ffff8,
                        0x007fffb8, 0x007fff38, 0x003ffe78, 0x003ffcf8,
                        0x003f01f8, 0x001ffff0, 0x000fffe0, 0x0007ffc0,
                        0x0003ff80, 0x0000fe00, 0x00008800, 0x00019800,
                        0x00011000, 0x00011000, 0x000ffc00, 0x00000000},
    [kOledPoseFlick] = {0x00000000, 0x000007c0, 0x000007c0, 0x000007c0,
                        0x00000400, 0x003e03c0, 0x007f07c0, 0x00ff8fc0,
                        0x11ffc600, 0x0fcfc3c0, 0x03cfffc0, 0x01ffffc0,
                        0x01ffffe0, 0x00ffffe0, 0x00fffff0, 0x007ffff8,
                        0x007fffb8, 0x007fff38, 0x003ffe78, 0x003ffcf8,
                        0x003f01f8, 0x001ffff0, 0x000fffe0, 0x0007ffc0,
                        0x0003ff80, 0x0000fe00, 0x00008800, 0x00019800,
                        0x00011000, 0x00011000, 0x000ffc00, 0x00000000},
    [kOledPoseBlink] = {0x00000000, 0x00000038, 0x0000003e, 0x0000003e,
                        0x0000000c, 0x003e007c, 0x007f00fc, 0x00ff80fc,
                        0x11ffc038, 0x0fffc1d8, 0x0387fff8, 0x01fffff8,
                        0x01fffff0, 0x00fffff0, 0x00fffff0, 0x007ffff8,
                        0x007fffb8, 0x007fff38, 0x003ffe78, 0x003ffcf8,
                        0x003f01f8, 0x001ffff0, 0x000fffe0, 0x0007ffc0,
                        0x0003ff80, 0x0000fe00, 0x00008800, 0x00019800,
                        0x00011000, 0x00011000, 0x000ffc00, 0x00000000},
    [kOledPoseHop] = {0x00000000, 0x00000038, 0x0000003e, 0x0000003e,
                      0x0000000c, 0x003e007c, 0x007f00fc, 0x00ff80fc,
                      0x11ffc038, 0x0fcfc1d8, 0x03cffff8, 0x01fffff8,
                      0x01fffff0, 0x00fffff0, 0x00fffff0, 0x007ffff8,
                      0x007fffb8, 0x007fff38, 0x003ffe78, 0x003ffcf8,
                      0x003f01f8, 0x001ffff0, 0x000fffe0, 0x0007ffc0,
                      0x0003ff80, 0x0000fe00, 0x00006600, 0x00000000,
                      0x00000000, 0x00000000, 0x00000000, 0x00000000},
};

// Drawn for Wren, not taken from another font.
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
    [':'] = {0x0d8, 0x0d8, 0x000, 0x000, 0x000, 0x000},
    ['C'] = {0x07e, 0x081, 0x081, 0x081, 0x081, 0x042},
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
    ['p'] = {0x3fc, 0x048, 0x084, 0x084, 0x084, 0x078},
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
// Whether the panel has its supply, which outlasts a chip reset.
static bool supplied;
static uint8_t frame[kPages * kOledWidth];
static int32_t clip_first;
static int32_t clip_end = kOledWidth;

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

void oled_init(void) {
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

  // Before the pads are driven: everything off, or as it is if a program before
  // this one has left the display on.
  CHECK_DIF_OK(dif_pinmux_mio_select_input(
      &pinmux, dt_gpio_periph_io(kDtGpio, kDtGpioPeriphIoGpio28), kDtPadIoa4));
  busy_spin_micros(1);
  bool vbat_off;
  CHECK_DIF_OK(dif_gpio_read(&gpio, kGpioVbat, &vbat_off));
  supplied = !vbat_off;
  for (size_t i = 0; i < ARRAYSIZE(kGpios); ++i) {
    bool is_supply = kGpios[i].pin == kGpioVdd || kGpios[i].pin == kGpioVbat;
    CHECK_DIF_OK(
        dif_gpio_write(&gpio, kGpios[i].pin, !(supplied && is_supply)));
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

void oled_on(void) {
  // The commands are those of Digilent's demos for the two boards, plus:
  // - the number of rows: with 64, the default, the picture is dimmer
  // - the write window: without it a second picture lands in memory not shown
  static const uint8_t kSetup[] = {
      0x8d, 0x14,  // charge pump on
      0xd9, 0xf1,  // pre-charge period
      0x81, 0x0f,  // contrast
      0xa0, 0xc0,  // column 0 left, row 0 at the top
      0xa8, 0x1f,  // 32 rows
      0xda, 0x00,  // rows wired in sequence
      0x20, 0x00,  // write along the rows, page after page
      0x21, 0,    kOledWidth - 1, 0x22, 0, kPages - 1,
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
  oled_clear();
  send(true, frame, sizeof(frame));
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioVbat, false));
  if (!supplied) {
    busy_spin_micros(100 * 1000);
    supplied = true;
  }
  send(false, kDisplayOn, sizeof(kDisplayOn));
}

void oled_off(void) {
  static const uint8_t kDisplayOff[] = {0xae};
  send(false, kDisplayOff, sizeof(kDisplayOff));
  // The panel needs time to discharge before the controller's supply goes.
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioVbat, true));
  supplied = false;
  busy_spin_micros(100 * 1000);
  // Not driven high without a supply.
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioData, false));
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioReset, false));
  CHECK_DIF_OK(dif_gpio_write(&gpio, kGpioVdd, true));
}

void oled_clear(void) {
  memset(frame, 0, sizeof(frame));
  oled_clip(0, kOledWidth);
}

void oled_clip(int32_t first, int32_t end) {
  clip_first = first;
  clip_end = end;
}

static void set_pixel(int32_t x, int32_t y) {
  CHECK(x >= 0 && x < kOledWidth && y >= 0 && y < kOledHeight);
  if (x >= clip_first && x < clip_end) {
    frame[y / 8 * kOledWidth + x] |= (uint8_t)(1u << (y % 8));
  }
}

void oled_draw_wren(int32_t column, int32_t row, oled_pose_t pose,
                    bool faces_left) {
  for (int32_t dy = 0; dy < 32; ++dy) {
    for (int32_t dx = 0; dx < 32; ++dx) {
      int32_t x = column + (faces_left ? 31 - dx : dx), y = row + dy;
      if ((kWren[pose][dy] >> dx & 1) && x >= 0 && x < kOledWidth && y >= 0 &&
          y < kOledHeight) {
        set_pixel(x, y);
      }
    }
  }
}

// The space that a letter takes, with the gap after it.
static int32_t advance(char letter) {
  switch (letter) {
    case '.':
      return 3;
    case ':':
      return 4;
    default:
      return kLetterWidth + 1;
  }
}

static void draw_text(int32_t x, int32_t y, const char *text) {
  for (; *text != '\0'; ++text) {
    CHECK((uint8_t)*text < ARRAYSIZE(kFont));
    const uint16_t *columns = kFont[(uint8_t)*text];
    // Every letter has a pixel in one of its first two columns.
    CHECK(*text == ' ' || (columns[0] | columns[1]) != 0, "no '%c' in the font",
          *text);
    for (int32_t dx = 0; dx < kLetterWidth; ++dx) {
      for (int32_t dy = 0; dy < kLetterHeight; ++dy) {
        if (columns[dx] >> dy & 1) {
          set_pixel(x + dx, y + dy);
        }
      }
    }
    x += advance(*text);
  }
}

// Ends before a column.
static void draw_text_before(int32_t end, int32_t y, const char *text) {
  int32_t x = end + 1;
  for (const char *c = text; *c != '\0'; ++c) {
    x -= advance(*c);
  }
  draw_text(x, y, text);
}

void oled_draw_labels(bool wren_right, uint32_t core_khz, const char *line) {
  char clock[] = "00.0";
  uint32_t tenths_mhz = (core_khz + 50) / 100;
  CHECK(tenths_mhz < 1000, "%u kHz has too many digits", core_khz);
  clock[0] = (char)('0' + tenths_mhz / 100);
  clock[1] = (char)('0' + tenths_mhz / 10 % 10);
  clock[3] = (char)('0' + tenths_mhz % 10);
  int32_t first = wren_right ? 0 : 32;
  draw_text(first, 0, kOledTop);
  draw_text(first, 11, kOledCore);
  draw_text(first, 22, line);
  draw_text_before(first + 96, 0, clock);
  draw_text_before(first + 96, 11, "MHz");
}

void oled_show(void) { send(true, frame, sizeof(frame)); }

void oled_print(void) {
  for (size_t y = 0; y < kOledHeight; ++y) {
    char row[kOledWidth + 1];
    for (size_t x = 0; x < kOledWidth; ++x) {
      row[x] = frame[y / 8 * kOledWidth + x] >> (y % 8) & 1 ? '#' : '.';
    }
    row[kOledWidth] = '\0';
    base_printf("%s\r\n", row);
  }
}
