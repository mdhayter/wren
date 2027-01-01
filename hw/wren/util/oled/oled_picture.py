#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Adds a picture with a program's name for the OLED to the file that is loaded.

The picture goes to an address after the flash. The test ROM sends it to the
OLED (hw/wren/sw/rom_display.c).
"""

import argparse
import pathlib
import sys

WIDTH, HEIGHT = 128, 32
TEXT = 32  # where the text starts, right of the wren

# As in hw/wren/sw/lib/oled.c: a row each, bit 0 at the left.
WREN = [
    0x00000000,
    0x00000038,
    0x0000003e,
    0x0000003e,
    0x0000000c,
    0x003e007c,
    0x007f00fc,
    0x00ff80fc,
    0x11ffc038,
    0x0fcfc1d8,
    0x03cffff8,
    0x01fffff8,
    0x01fffff0,
    0x00fffff0,
    0x00fffff0,
    0x007ffff8,
    0x007fffb8,
    0x007fff38,
    0x003ffe78,
    0x003ffcf8,
    0x003f01f8,
    0x001ffff0,
    0x000fffe0,
    0x0007ffc0,
    0x0003ff80,
    0x0000fe00,
    0x00008800,
    0x00019800,
    0x00011000,
    0x00011000,
    0x000ffc00,
    0x00000000,
]

# Rows from the top, 8 above the line and 2 below; "." is an empty row.
# The letters of hw/wren/sw/lib/oled.c, 6 wide.
LETTERS = {
    ".": ". . . . . . ## ##",
    "0": ".####. #....# #...## #..#.# #.#..# ##...# #....# .####.",
    "1": "..#... .##... ..#... ..#... ..#... ..#... ..#... .###..",
    "2": ".####. #....# .....# ....#. ...#.. ..#... .#.... ######",
    "3": ".####. #....# .....# ..###. .....# .....# #....# .####.",
    "4": "....#. ...##. ..#.#. .#..#. #...#. ###### ....#. ....#.",
    "5": "###### #..... #####. .....# .....# .....# #....# .####.",
    "6": "..###. .#.... #..... #.###. ##...# #....# #....# .####.",
    "7": "###### .....# ....#. ....#. ...#.. ...#.. ..#... ..#...",
    "8": ".####. #....# #....# .####. #....# #....# #....# .####.",
    "9": ".####. #....# #....# #...## .###.# .....# ....#. .###..",
    "H": "#....# #....# #....# ###### #....# #....# #....# #....#",
    "I": ".###.. ..#... ..#... ..#... ..#... ..#... ..#... .###..",
    "K": "#....# #...#. #..#.. ###... #..#.. #...#. #....# #....#",
    "M": "#....# ##..## #.##.# #.##.# #....# #....# #....# #....#",
    "R": "#####. #....# #....# #####. #..#.. #...#. #....# #....#",
    "V": "#....# #....# #....# #....# .#..#. .#..#. ..##.. ..##..",
    "_": ". . . . . . . . ######",
    "a": ". . .####. .....# .##### #....# #...## .###.#",
    "b": "#..... #..... #.###. ##...# #....# #....# ##...# #.###.",
    "c": ". . .####. #....# #..... #..... #....# .####.",
    "d": ".....# .....# .###.# #...## #....# #....# #...## .###.#",
    "e": ". . .####. #....# ###### #..... #....# .####.",
    "f": "..###. .#...# .#.... ####.. .#.... .#.... .#.... .#....",
    "g": ". . .###.# #...## #....# #....# #...## .###.# .....# .####.",
    "h": "#..... #..... #.###. ##...# #....# #....# #....# #....#",
    "i": "..#... . .##... ..#... ..#... ..#... ..#... .###..",
    "k": "#..... #..... #...#. #..#.. ###... #..#.. #...#. #....#",
    "l": ".##... ..#... ..#... ..#... ..#... ..#... ..#... .###..",
    "m": ". . ###.#. #.##.# #.##.# #.##.# #.##.# #.##.#",
    "n": ". . #.###. ##...# #....# #....# #....# #....#",
    "o": ". . .####. #....# #....# #....# #....# .####.",
    "p": ". . #.###. ##...# #....# #....# ##...# #.###. #..... #.....",
    "r": ". . #.###. ##...# #..... #..... #..... #.....",
    "s": ". . .##### #..... .####. .....# #....# .####.",
    "t": "..#... ..#... #####. ..#... ..#... ..#... ..#..# ...##.",
    "u": ". . #....# #....# #....# #....# #...## .###.#",
    "v": ". . #....# #....# #....# .#..#. .#..#. ..##..",
    "w": ". . #....# #....# #.##.# #.##.# #.##.# .#..#.",
    "x": ". . #....# .#..#. ..##.. ..##.. .#..#. #....#",
    "y": ". . #....# #....# #....# #...## .###.# .....# #....# .####.",
    "z": ". . ###### ....#. ...#.. ..#... .#.... ######",
}

# For long names: 4 wide, m and w 5.
NARROW = {
    "0": ".##. #..# #..# #..# #..# #..# #..# .##.",
    "1": ".#.. ##.. .#.. .#.. .#.. .#.. .#.. ###.",
    "2": ".##. #..# ...# ...# ..#. .#.. #... ####",
    "3": "###. ...# ...# .##. ...# ...# ...# ###.",
    "4": "#..# #..# #..# #### ...# ...# ...# ...#",
    "5": "#### #... #... ###. ...# ...# ...# ###.",
    "6": ".### #... #... ###. #..# #..# #..# .##.",
    "7": "#### ...# ...# ..#. ..#. .#.. .#.. .#..",
    "8": ".##. #..# #..# .##. #..# #..# #..# .##.",
    "9": ".##. #..# #..# .### ...# ...# ...# ###.",
    "_": ". . . . . . . . ####",
    "a": ". . .##. ...# .### #..# #..# .###",
    "b": "#... #... ###. #..# #..# #..# #..# ###.",
    "c": ". . .### #... #... #... #... .###",
    "d": "...# ...# .### #..# #..# #..# #..# .###",
    "e": ". . .##. #..# #### #... #... .###",
    "f": "..## .#.. ###. .#.. .#.. .#.. .#.. .#..",
    "g": ". . .### #..# #..# #..# #..# .### ...# .##.",
    "h": "#... #... ###. #..# #..# #..# #..# #..#",
    "i": ".#.. . ##.. .#.. .#.. .#.. .#.. ###.",
    "j": "..#. . .##. ..#. ..#. ..#. ..#. ..#. ..#. ##..",
    "k": "#... #... #..# #.#. ##.. ##.. #.#. #..#",
    "l": "##.. .#.. .#.. .#.. .#.. .#.. .#.. ###.",
    "m": ". . ####. #.#.# #.#.# #.#.# #.#.# #.#.#",
    "n": ". . ###. #..# #..# #..# #..# #..#",
    "o": ". . .##. #..# #..# #..# #..# .##.",
    "p": ". . ###. #..# #..# #..# #..# ###. #... #...",
    "q": ". . .### #..# #..# #..# #..# .### ...# ...#",
    "r": ". . #.## ##.. #... #... #... #...",
    "s": ". . .### #... .##. ...# ...# ###.",
    "t": ".#.. .#.. ###. .#.. .#.. .#.. .#.. ..##",
    "u": ". . #..# #..# #..# #..# #..# .###",
    "v": ". . #..# #..# #..# #..# .##. .##.",
    "w": ". . #.#.# #.#.# #.#.# #.#.# #.#.# .#.#.",
    "x": ". . #..# #..# .##. .##. #..# #..#",
    "y": ". . #..# #..# #..# #..# #..# .### ...# .##.",
    "z": ". . #### ...# ..#. .#.. #... ####",
}


def width(font, string):
    """Without the gap after the last letter."""
    return sum(max(map(len, font[ch].split())) + 1 for ch in string) - 1


def draw(picture, font, x, y, string):
    for ch in string:
        rows = font[ch].split()
        for r, row in enumerate(rows):
            for c, dot in enumerate(row):
                if dot == "#":
                    picture.add((x + c, y + r))
        x += max(map(len, rows)) + 1


def lay_out(name, mhz_width):
    """Returns the font and the name on one line or, if it is too long, two."""
    room = WIDTH - TEXT
    for font in (LETTERS, NARROW):
        if width(font, name) <= room:
            return font, [name]
    first_room = room - mhz_width - 4  # "MHz" is on the same line
    for short in (name, name.removesuffix("_test")):
        # As much as possible on the first line.
        for i in reversed([i + 1 for i, ch in enumerate(short) if ch == "_"]):
            if (width(NARROW, short[:i]) <= first_room and
                    width(NARROW, short[i:]) <= room):
                return NARROW, [short[:i], short[i:]]
    while width(NARROW, name) > room:
        name = name[:-1]
    return NARROW, [name]


def make_picture(top, core, mhz, name):
    """Returns the set of lit dots."""
    picture = {(x, y)
               for y, row in enumerate(WREN)
               for x in range(32) if row >> x & 1}
    mhz_width = width(LETTERS, "MHz")
    draw(picture, LETTERS, TEXT, 0, top)
    draw(picture, LETTERS, WIDTH - width(LETTERS, mhz), 0, mhz)
    draw(picture, LETTERS, WIDTH - mhz_width, 11, "MHz")
    font, lines = lay_out(name, mhz_width)
    if len(lines) == 1:
        lines = [None] + lines
        draw(picture, LETTERS, TEXT, 11, core)
    for y, line in zip((11, 22), lines):
        if line:
            draw(picture, font, TEXT, y, line)
    return picture


def to_bytes(picture):
    """For the display: strips of 8 rows, a byte for each column of a strip."""
    return bytes(
        sum(1 << bit for bit in range(8) if (x, y + bit) in picture)
        for y in range(0, HEIGHT, 8) for x in range(WIDTH))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--top", required=True)
    parser.add_argument("--core", required=True)
    parser.add_argument("--mhz", required=True, help="the core's clock")
    parser.add_argument("--name", required=True, help="the program's name")
    parser.add_argument("--address", type=int, help="where the picture goes")
    parser.add_argument("program", type=pathlib.Path, nargs="?")
    parser.add_argument("out",
                        type=pathlib.Path,
                        nargs="?",
                        help="without it, the picture is printed")
    args = parser.parse_args()
    # A name can have any character, the letters are only those of tests so far.
    name = "".join(ch if ch in NARROW else "_" for ch in args.name.lower())
    picture = make_picture(args.top, args.core, args.mhz, name)
    if not args.out:
        for y in range(HEIGHT):
            print("".join(".#"[(x, y) in picture] for x in range(WIDTH)))
        return
    if args.address is None:
        parser.error("--address is needed")
    program = args.program.read_bytes()
    if len(program) > args.address:
        sys.exit(f"{args.program} is larger than {args.address} bytes")
    # Erased flash reads as ones, and the loader skips pages of them.
    args.out.write_bytes(
        program.ljust(args.address, b"\xff") + to_bytes(picture))


if __name__ == "__main__":
    main()
