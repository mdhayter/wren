// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef OPENTITAN_HW_WREN_SW_LIB_OLED_H_
#define OPENTITAN_HW_WREN_SW_LIB_OLED_H_

/**
 * @file
 * @brief The board's OLED (128x32 pixels, SSD1306 controller) on `spi_host1`,
 * and what Wren's programs draw on it.
 *
 * The display is write-only. What can be checked is checked: every byte sent
 * also has to appear on the data pad, which the pin multiplexer gives back to
 * `spi_host1`'s SD1. A failed check ends the program.
 *
 * Drawing goes into a frame in memory; `oled_show()` sends it.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
  kOledWidth = 128,
  kOledHeight = 32,
};

/**
 * What the wren does.
 */
typedef enum oled_pose {
  kOledPoseStand,
  /** The tail is further up. */
  kOledPoseFlick,
  /** The eye is closed. */
  kOledPoseBlink,
  /** In the air, with folded legs. */
  kOledPoseHop,
} oled_pose_t;

/**
 * Sets up `spi_host1`, the GPIOs and the pads. The display stays off, or on if
 * an earlier program has left it on.
 */
void oled_init(void);

/**
 * Turns the display on, with an empty frame.
 */
void oled_on(void);

/**
 * Turns the display and its supplies off.
 */
void oled_off(void);

/**
 * Empties the frame, and lets drawing change all of it.
 */
void oled_clear(void);

/**
 * Lets drawing change only some columns.
 *
 * @param first The first column.
 * @param end The column after the last one.
 */
void oled_clip(int32_t first, int32_t end);

/**
 * Draws the wren at any column, also partly outside the display.
 *
 * It takes 29 of 32 columns: the first ones, or the last ones if it faces left.
 *
 * @param column The first of the 32 columns.
 * @param row The first of the 32 rows.
 * @param pose What it does.
 * @param faces_left Mirrored.
 */
void oled_draw_wren(int32_t column, int32_t row, oled_pose_t pose,
                    bool faces_left);

/**
 * Draws the three lines of text (the top's name, its core, and one to choose)
 * and the core's clock, for a wren on one side of the display.
 *
 * @param wren_right The wren is on the right, otherwise on the left.
 * @param core_khz The core's clock.
 * @param line The third line, at most 13 letters. Only the letters in the
 * font.
 */
void oled_draw_labels(bool wren_right, uint32_t core_khz, const char *line);

/**
 * Sends the frame to the display.
 */
void oled_show(void);

/**
 * Prints the frame on the console, `#` for a lit pixel.
 */
void oled_print(void);

/**
 * The name of the top that the software is built for.
 */
extern const char kOledTop[];

/**
 * The name of its core.
 */
extern const char kOledCore[];

#endif  // OPENTITAN_HW_WREN_SW_LIB_OLED_H_
