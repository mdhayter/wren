#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Draw the README's block diagrams: the chip alone, and on each board with what is attached.

Writes doc/wren-chip.svg, doc/wren-genesys2.svg and doc/wren-nexysvideo.svg. The drawings are
written by hand below, not read from the tops: change them when a block, a clock or a pin changes.
It fails, and writes nothing, if a text doesn't fit its box.

It needs fonttools (`pip install fonttools`) and a directory with these fonts, from ofl/firasans
and ofl/firamono in github.com/google/fonts: FiraSans-Regular.ttf, FiraSans-Medium.ttf,
FiraSans-SemiBold.ttf, FiraSans-Italic.ttf and FiraMono-Regular.ttf. The letters become outlines,
so that the drawings look the same everywhere and need no fonts.
"""

import argparse
import re
import sys
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.ttLib import TTFont

OUT_DIR = Path(__file__).resolve().parent.parent / "doc"

FONTS = {
    "regular": "FiraSans-Regular",
    "medium": "FiraSans-Medium",
    "bold": "FiraSans-SemiBold",
    "italic": "FiraSans-Italic",
    "mono": "FiraMono-Regular",
}

# Colours: text and outlines, small text, lines; then what is on a Pmod or on the board (outline
# and fill).
INK, GREY, LINE = "#1d2830", "#5b6872", "#46545e"
PMOD, PMOD_FILL = "#1f6f9f", "#e6f2f9"
BOARD, BOARD_FILL = "#6b757c", "#f3f4f5"
DASH = "5 4"

# The clocks, by the name used below: colour and label.
CLOCKS = {
    "main": ("#fbe3c0", "main clock"),
    "usb": ("#e4d8f3", "USB"),
    "io": ("#bfe3c8", "IO"),
    "io2": ("#dff2e0", "IO / 2"),
    "io4": ("#d6e6f5", "IO / 4"),
}

CORES = ["Ibex", "Kudu", "VexiiRiscv"]

# In a box's text, "~" starts a line of small text and "`" a block's name in the sources.

# On the main crossbar, between the crossbars: text and clock.
MEMORIES = [
    ("ROM, 32 KiB", "main"),
    ("SRAM, 128 KiB", "main"),
    ("Flash, 64 KiB", "io"),
    (["Interrupt controller", "`rv_plic"], "main"),
]

# On the peripheral crossbar, without pins (all on IO / 4).
INTERNAL = [
    ["Timer", "`rv_timer"],
    ["Always-on timer", "`aon_timer"],
    ["Power manager", "`pwrmgr"],
    ["Reset manager", "`rstmgr"],
    ["Clock manager", "`clkmgr"],
    ["Analog (AST)", "`ast"],
]

# On the peripheral crossbar, with pins: block, text and clock. The first DIRECT_PINS have pins of
# their own; the others go through the pin multiplexer. i2c0 is last, next to the debug module's
# JTAG, because they can share a Pmod.
PERIPHERALS = [
    ("spi_host0", "SPI host 0", "io"),
    ("spi_device", "SPI device", "io4"),
    ("pwm", "PWM", "io4"),
    ("spi_host1", "SPI host 1", "io2"),
    ("uart0", "UART 0", "io4"),
    ("uart1", "UART 1", "io4"),
    ("gpio", "GPIO", "io4"),
    ("i2c0", "I\u00b2C 0", "io4"),
]
DIRECT_PINS = 2

# What is on the board for these blocks. spi_device's box is also pwm's.
ON_BOARD = {
    "spi_host0": ["Quad-SPI flash", "~S25FL256S"],
    "spi_device": ["FT2232H (USB PROG)", "~bootstrap, PWM test"],
    "spi_host1": ["OLED", "~SSD1306"],
    "uart0": ["USB UART port", "~console"],
    "gpio": ["LEDs, buttons, switches"],
}

# The boards: name, and the Pmod connectors of uart1, i2c0 and the debug module's JTAG adapter.
# i2c0_option is another connector for i2c0's PmodHYGRO, in another build; it must be the JTAG
# adapter's. _draw_usb() has what differs for USB.
BOARDS = {
    "genesys2": {
        "name": "Genesys 2",
        "uart1": "JC",
        "i2c0": "JA",
        "i2c0_option": "JD",
        "jtag": "JD",
    },
    "nexysvideo": {
        "name": "Nexys Video",
        "uart1": "JXADC",
        "i2c0": "JA",
        "i2c0_option": None,
        "jtag": "JA",
    },
}

# Horizontal positions (left edges) and widths.
CHIP_X, CHIP_END = 176, 820
LEFT_X, LEFT_W = 192, 138  # the core and the USB blocks
MAIN_X, BAR_W = 354, 32  # the main crossbar; the peripheral crossbar is as wide
MIDDLE_X, MIDDLE_W = 410, 152  # between the crossbars
PERI_X = 586  # the peripheral crossbar
RIGHT_X, RIGHT_W = 642, 106  # the peripherals with pins
MUX_X, MUX_W = 772, 30  # the pin multiplexer
OUTER_LEFT_X, OUTER_LEFT_W = -24, 132  # outside the chip, for USB
OUTER_X, OUTER_W = CHIP_END + 26, 168  # outside the chip, for the rest
CONNECTOR_W = 42  # the part of a box with the connector's name

# Vertical positions and heights.
TOP = 86
ROW, ROW_H = 47, 36  # the peripherals with pins: distance and height
SMALL_H = 30  # the blocks between the crossbars
PERI_END = TOP + 7 * ROW + ROW_H + 34
SMALL_ROW = (PERI_END - TOP - SMALL_H) / 10
DEBUG_Y, DEBUG_H = PERI_END + 14, 42
END = DEBUG_Y + DEBUG_H


class Font:
    """The outlines and widths of a font's letters."""

    def __init__(self, path):
        self._font = TTFont(path)
        self._glyphs = self._font.getGlyphSet()
        self._names = self._font.getBestCmap()
        self.units = self._font["head"].unitsPerEm

    def advance(self, char):
        return self._glyphs[self._names[ord(char)]].width

    def width(self, text, size):
        return sum(self.advance(c) for c in text) * size / self.units

    def outline(self, char):
        pen = SVGPathPen(self._glyphs)
        self._glyphs[self._names[ord(char)]].draw(pen)
        return pen.getCommands()


class Drawing:
    """An SVG drawing, with text as outlines."""

    def __init__(self, fonts):
        self.fonts = fonts
        self.problems = []
        self._items = []
        self._letters = {}

    def rect(self, x, y, w, h, fill, stroke=INK, sw=1.2, r=3):
        self._items.append(
            f'<rect x="{x:g}" y="{y:g}" width="{w:g}" height="{h:g}" rx="{r}" '
            f'fill="{fill}" stroke="{stroke}" stroke-width="{sw}"/>')

    def text(self,
             x,
             y,
             text,
             size,
             font,
             fill=INK,
             align="middle",
             rotate=False,
             room=None):
        """Write text on the baseline y. With rotate, upwards, with its middle at y."""
        width = self.fonts[font].width(text, size)
        if room is not None and width > room:
            self.problems.append(
                f"'{text}' is {width:.0f} wide, but has room for {room:.0f}")
        start = {"start": 0, "middle": -width / 2, "end": -width}[align]
        letters, pos = [], 0
        for char in text:
            if char != " ":
                name = f"{font}-{ord(char):x}"
                self._letters.setdefault(name, self.fonts[font].outline(char))
                letters.append(f'<use href="#{name}"' +
                               (f' x="{pos:g}"' if pos else "") + "/>")
            pos += self.fonts[font].advance(char)
        if rotate:
            place = f"translate({x:g} {y - start:.2f}) rotate(-90)"
        else:
            place = f"translate({x + start:.2f} {y:.2f})"
        scale = size / self.fonts[font].units
        self._items.append(
            f'<g fill="{fill}" transform="{place} scale({scale:.5f} {-scale:.5f})">'
            f'{"".join(letters)}</g>')

    def line(self, x0, y0, x1, y1, sw=1.8, color=LINE, dash=None):
        dashes = f' stroke-dasharray="{dash}"' if dash else ""
        self._items.append(
            f'<path fill="none" stroke="{color}" stroke-width="{sw}"{dashes} '
            f'd="M{x0:g} {y0:g}L{x1:g} {y1:g}"/>')

    def arrow(self, x0, x1, y, sw=1.4):
        """A horizontal arrow from x0 to x1."""
        back = -1 if x1 > x0 else 1
        self._items.append(
            f'<path fill="{LINE}" d="M{x1:g} {y:g}L{x1 + 7 * back:g} {y - 3.6:g}'
            f'L{x1 + 7 * back:g} {y + 3.6:g}Z"/>')
        self.line(x0, y, x1 + 5 * back, y, sw)

    def dot(self, x, y):
        self._items.append(
            f'<circle cx="{x:g}" cy="{y:g}" r="3.6" fill="{INK}"/>')

    def lines(self, x, y, w, h, text, size=12.0):
        """Write one or more lines in the middle of an area ("~" and "`": see above)."""
        spec = []
        for line in [text] if isinstance(text, str) else text:
            if line[0] == "~":
                spec.append((line[1:], 10.8, "regular", GREY, 13.5))
            elif line[0] == "`":
                spec.append((line[1:], 10, "mono", GREY, 13.5))
            else:
                spec.append((line, size, "medium", INK, size + 2.8))
        total = sum(s[4] for s in spec)
        if total > h:
            self.problems.append(
                f"{text} is {total:.0f} high, but has room for {h:.0f}")
        y += (h - total) / 2
        for line, line_size, font, fill, height in spec:
            self.text(x + w / 2,
                      y + height / 2 + line_size * 0.35,
                      line,
                      line_size,
                      font,
                      fill,
                      room=w - 6)
            y += height

    def box(self, x, y, w, h, text, fill, stroke=INK, size=12.0):
        self.rect(x, y, w, h, fill, stroke)
        self.lines(x, y, w, h, text, size)

    def connector(self, x, y, h, name):
        """A Pmod connector's name, beside what is on it."""
        self.rect(x, y, CONNECTOR_W, h, PMOD, PMOD)
        self.text(x + CONNECTOR_W / 2,
                  y + h / 2 + 4,
                  name,
                  11.5,
                  "bold",
                  "#fff",
                  room=38)

    def connector_above(self, x, y, w, name):
        self.rect(x, y, w, 17, PMOD, PMOD)
        self.text(x + w / 2,
                  y + 12.8,
                  f"Pmod {name}",
                  11,
                  "bold",
                  "#fff",
                  room=w - 4)

    def key(self, x, y, fill, stroke, label):
        """An entry of a key; returns its width."""
        self.rect(x, y - 9, 14, 11, fill, stroke, 1, 2)
        self.text(x + 19, y, label, 11, "regular", align="start")
        return 19 + self.fonts["regular"].width(label, 11)

    def svg(self, x, w, title):
        """The drawing from x, w wide, as an SVG file's content."""
        y, h = 4, END + 26
        items = "\n".join(self._items)
        letters = "\n".join(f'<path id="{n}" d="{d}"/>'
                            for n, d in sorted(self._letters.items()))
        # Every letter used must have its outline: a missing one would only leave a gap.
        assert set(re.findall(r'href="#([\w-]+)"',
                              items)) == set(self._letters)
        return f"""\
<svg xmlns="http://www.w3.org/2000/svg" width="{w:g}" height="{h:g}" \
viewBox="{x:g} {y:g} {w:g} {h:g}" role="img">
<!--
Copyright Mark Hayter.
Licensed under the Apache License, Version 2.0, see LICENSE for details.
SPDX-License-Identifier: Apache-2.0

Drawn by util/draw-diagrams.py: change that, not this file.
-->
<title>{title}</title>
<rect x="{x:g}" y="{y:g}" width="{w:g}" height="{h:g}" fill="#fff"/>
<defs>
{letters}
</defs>
{items}
</svg>
"""


def _clock_key(d):
    gap = 16
    widths = [
        19 + d.fonts["regular"].width(label, 11)
        for _, label in CLOCKS.values()
    ]
    x = CHIP_END - 18 - sum(widths) - gap * (len(widths) - 1)
    d.text(x, 36, "Clock of each block:", 11, "italic", GREY, "start")
    for fill, label in CLOCKS.values():
        x += d.key(x, 54, fill, INK, label) + gap


def _bar(d, x, y, w, end, clock, text):
    """An upright crossbar or pin multiplexer."""
    d.rect(x, y, w, end - y, CLOCKS[clock][0], sw=1.8)
    d.text(x + w / 2 + 5, (y + end) / 2, text, 15, "bold", rotate=True)


def _draw_core(d, h):
    fill = CLOCKS["main"][0]
    d.rect(LEFT_X, TOP, LEFT_W, h, fill, sw=2.2)
    for i, core in enumerate(CORES):
        y = TOP + 34 + 26 * i
        d.text(LEFT_X + 36, y, core, 17.5, "bold", align="start")
        if i:
            d.text(LEFT_X + 31, y, "or", 13, "italic", GREY, "end")
    middle, room = LEFT_X + LEFT_W / 2, LEFT_W - 6
    d.text(middle,
           TOP + h - 28,
           "32-bit core with",
           11.5,
           "regular",
           GREY,
           room=room)
    d.text(middle,
           TOP + h - 14,
           "4 KiB instruction cache",
           11.5,
           "regular",
           GREY,
           room=room)
    for y in (TOP + 40, TOP + 100):  # instructions and data
        d.arrow(LEFT_X + LEFT_W, MAIN_X, y, 1.8)


def _draw_usb(d, board, device, host):
    """What the USB blocks are on.

    device is the y of usbdev's port, host those of the USB host's two. Lines that meet at a port
    are a choice; a dashed one needs another build.
    """
    x, w = OUTER_LEFT_X, OUTER_LEFT_W

    def link(y, port, dash=None):
        d.line(x + w, y, LEFT_X, port, dash=dash)

    y = 188 if board == "genesys2" else 246
    d.connector_above(x, y, w, "JB")
    d.box(x, y + 17, w, 66,
          ["Dual USB PMOD", "~on J1", "or USB-C PMOD", "~on debug connection"],
          PMOD_FILL, PMOD)
    d.box(x, y + 83, w, 30, "or USB PHY PMOD", PMOD_FILL, PMOD)
    link(y + 50, device)
    link(y + 98, device, DASH)

    pmod, pmod_h = host[0] - 24, host[1] - host[0] + 48
    d.rect(x, pmod, w, pmod_h, PMOD_FILL, PMOD)
    if board == "genesys2":
        phy, phy_end = y + 131, pmod - 18
        d.box(x, phy, w, phy_end - phy,
              ["TUSB1210 PHY", "~host: USB-A J7A", "~or device: USB OTG J6"],
              BOARD_FILL, BOARD)
        link(phy + 20, device, DASH)
        link(phy_end - 20, host[0])
        connector, note = "JA", "~with PmodHYGRO on JD"
        link(host[0] + 14, host[0], DASH)
        link(host[1], host[1], DASH)
    else:
        connector, note = "JC", "~2 USB-A ports"
        for port in host:
            link(port, port)
    d.connector_above(x, pmod, w, connector)
    d.lines(x, pmod + 17, w, pmod_h - 17, ["PMOD-USBHOST", note])


def _draw_left(d, board):
    """The core, usbdev and the USB host, and what is attached to them."""
    core_h, gap = 3 * SMALL_ROW + SMALL_H, 34
    _draw_core(d, core_h)
    h = (END - TOP - core_h - 2 * gap) / 2
    right = LEFT_X + LEFT_W

    y = TOP + core_h + gap
    d.box(LEFT_X,
          y,
          LEFT_W,
          h, ["USB device", "`usbdev"],
          CLOCKS["usb"][0],
          size=13)
    device = y + h / 2
    d.arrow(MAIN_X, right, device)

    y += h + gap
    d.box(LEFT_X,
          y,
          LEFT_W,
          h, ["USB host", "`usb_ohci"],
          CLOCKS["main"][0],
          size=13)
    middle = y + h / 2
    d.arrow(MAIN_X, right, middle - 10)
    d.arrow(right, MAIN_X, middle + 10)
    host = [middle - 24, middle + 24]

    if board:
        _draw_usb(d, board, device, host)
    for port in [device] + host:
        if not board:
            d.line(LEFT_X, port, CHIP_X - 28, port)
        d.dot(LEFT_X, port)


def _draw_middle(d):
    """The blocks between the crossbars, except the debug module."""

    def small(row, text, clock, size):
        y = TOP + row * SMALL_ROW
        d.box(MIDDLE_X,
              y,
              MIDDLE_W,
              SMALL_H,
              text,
              CLOCKS[clock][0],
              size=size)
        return y + SMALL_H / 2

    for i, (text, clock) in enumerate(MEMORIES):
        y = small(i, text, clock, 13 if isinstance(text, str) else 11.5)
        d.arrow(MAIN_X + BAR_W, MIDDLE_X, y)
    d.arrow(MAIN_X + BAR_W, PERI_X,
            TOP + len(MEMORIES) * SMALL_ROW + SMALL_H / 2, 1.8)
    for i, text in enumerate(INTERNAL):
        y = small(len(MEMORIES) + 1 + i, text, "io4", 11.5)
        d.arrow(PERI_X, MIDDLE_X + MIDDLE_W, y)


def _draw_debug(d):
    """The debug module; its JTAG pins go through the pin multiplexer."""
    y = DEBUG_Y + DEBUG_H / 2
    d.box(MIDDLE_X,
          DEBUG_Y,
          MIDDLE_W,
          DEBUG_H, ["Debug module (JTAG)", "`rv_dm"],
          CLOCKS["main"][0],
          size=12.5)
    d.arrow(MAIN_X + BAR_W, MIDDLE_X, y - 9)
    d.arrow(MIDDLE_X, MAIN_X + BAR_W, y + 9)
    d.line(MIDDLE_X + MIDDLE_W, y, MUX_X, y)
    d.line(MUX_X + MUX_W, y, OUTER_X, y)


def _draw_peripherals(d):
    for i, (_, text, clock) in enumerate(PERIPHERALS):
        y = TOP + i * ROW
        d.box(RIGHT_X, y, RIGHT_W, ROW_H, text, CLOCKS[clock][0], size=13)
        y += ROW_H / 2
        d.arrow(PERI_X + BAR_W, RIGHT_X, y)
        if i < DIRECT_PINS:
            d.line(RIGHT_X + RIGHT_W, y, OUTER_X, y)
        else:
            d.line(RIGHT_X + RIGHT_W, y, MUX_X, y)
            d.line(MUX_X + MUX_W, y, OUTER_X, y)
    # The pin multiplexer's registers.
    d.arrow(PERI_X + BAR_W, MUX_X, PERI_END - 17)


def _draw_right_parts(d, board):
    """What is attached to the peripherals and to the debug module."""
    rows = {name: TOP + i * ROW for i, (name, _, _) in enumerate(PERIPHERALS)}
    on_pmod_x, on_pmod_w = OUTER_X + CONNECTOR_W, OUTER_W - CONNECTOR_W
    for name, text in ON_BOARD.items():
        h = ROW_H + (ROW if name == "spi_device" else 0)
        d.box(OUTER_X, rows[name], OUTER_W, h, text, BOARD_FILL, BOARD)
    hygro = ["PmodHYGRO"]
    if board["i2c0_option"]:
        hygro.append(f"~unless {board['i2c0']} used for USB")
    for name, text in (("uart1", "PmodUSBUART"), ("i2c0", hygro)):
        d.box(on_pmod_x, rows[name], on_pmod_w, ROW_H, text, PMOD_FILL, PMOD)
        d.connector(OUTER_X, rows[name], ROW_H, board[name])

    # The JTAG adapter is on a cable. Its connector can be the PmodHYGRO's too.
    y = DEBUG_Y + DEBUG_H / 2
    connector_y = y - ROW_H / 2
    if board["i2c0"] == board["jtag"]:
        connector_y = rows["i2c0"]
    elif board["i2c0_option"] == board["jtag"]:
        connector_y = rows["i2c0"] + ROW_H + 11
        d.box(on_pmod_x, connector_y, on_pmod_w, 28, "or PmodHYGRO", PMOD_FILL,
              PMOD)
        pin = rows["i2c0"] + ROW_H / 2
        d.line(MUX_X + MUX_W, pin, OUTER_X, connector_y + 14, dash=DASH)
        d.dot(MUX_X + MUX_W, pin)
    d.connector(OUTER_X, connector_y, y + ROW_H / 2 - connector_y,
                board["jtag"])
    adapter_x = on_pmod_x + 24
    d.line(on_pmod_x, y, adapter_x, y, 2.4, PMOD)
    d.box(adapter_x, y - ROW_H / 2, OUTER_X + OUTER_W - adapter_x, ROW_H,
          ["FT232H adapter", "~JTAG"], "#fff", PMOD)


def draw(fonts, board):
    """Draw the chip (board None) or a board; returns the drawing and its SVG."""
    d = Drawing(fonts)
    d.rect(CHIP_X, 16, CHIP_END - CHIP_X, END + 2, "#fff", sw=1.8, r=4)
    d.text(CHIP_X + 16, 54, "Wren", 27, "bold", align="start")
    _clock_key(d)
    _bar(d, MAIN_X, TOP, BAR_W, END, "main", "Main crossbar")
    _bar(d, PERI_X, TOP, BAR_W, PERI_END, "io4", "Peripheral crossbar")
    _bar(d, MUX_X, TOP + DIRECT_PINS * ROW, MUX_W, END, "io4",
         "Pin multiplexer")
    _draw_left(d, board)
    _draw_middle(d)
    _draw_debug(d)
    _draw_peripherals(d)
    if not board:
        x = CHIP_X - 40
        return d, d.svg(x, OUTER_X + 12 - x, "Block diagram of Wren")

    name = BOARDS[board]["name"]
    d.text(CHIP_X + 88, 54, f"for the {name}", 13.5, "regular", GREY, "start")
    _draw_right_parts(d, BOARDS[board])
    x = OUTER_LEFT_X
    d.key(x, 40, BOARD_FILL, BOARD, "on the board")
    d.key(x, 58, PMOD_FILL, PMOD, "on a Pmod connector")
    d.key(x, 76, "#fff", PMOD, "on a cable from one")
    d.line(x, 90, x + 14, 90, dash="4 3")
    d.text(x + 19,
           94,
           "option, in another build",
           11,
           "regular",
           align="start")
    x -= 12
    return d, d.svg(x, OUTER_X + OUTER_W + 12 - x,
                    f"Block diagram of Wren on the {name}")


def main():
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("fonts", type=Path, help="directory with the fonts")
    parser.add_argument("--out",
                        type=Path,
                        default=OUT_DIR,
                        help="default: this repository's doc")
    args = parser.parse_args()

    missing = [
        f"{f}.ttf" for f in FONTS.values()
        if not (args.fonts / f"{f}.ttf").is_file()
    ]
    if missing:
        sys.exit(f"Not in {args.fonts}: {', '.join(missing)}")
    fonts = {name: Font(args.fonts / f"{f}.ttf") for name, f in FONTS.items()}

    files, problems = {}, []
    for board in (None, *BOARDS):
        drawing, svg = draw(fonts, board)
        files[f"wren-{board or 'chip'}.svg"] = svg
        problems += [f"{board or 'chip'}: {p}" for p in drawing.problems]
    if problems:
        sys.exit("\n".join(problems))
    for name, svg in files.items():
        (args.out / name).write_text(svg, encoding="utf-8")


if __name__ == "__main__":
    main()
