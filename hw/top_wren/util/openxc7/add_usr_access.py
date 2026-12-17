#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Add a USR_ACCESS (AXSS register) write to a 7-series .bit from xc7frames2bit.

Vivado writes the BITSTREAM.CONFIG.USR_ACCESS value as a type-1 write to the AXSS register
(header 0x3001A001, then the value). opentitantool needs that packet: `fpga load-bitstream` reads
it to tell bitstreams apart, and the test splice rewrites it (`update-usr-access`). xc7frames2bit
writes no AXSS packet, so this inserts one after the COR1 write, and fixes the length in the .bit
header. xc7frames2bit writes no CRC check (only the RCRC command), so no CRC needs updating; the
script refuses a bitstream that has one, or that already has an AXSS write.

Usage: add_usr_access.py <in.bit> <out.bit> [value, hex, default 0]
"""
import struct
import sys

SYNC = b"\xaa\x99\x55\x66"
AXSS_WRITE = 0x3001A001
REG_CRC, REG_COR1, REG_AXSS, REG_FDRI = 0, 14, 13, 2


def packets(data, start):
    """Yield (offset, register, word count) of each type-1 write, skipping payloads."""
    i = start
    while i + 4 <= len(data):
        w = struct.unpack(">I", data[i:i + 4])[0]
        if w >> 29 == 1:
            reg, n = (w >> 13) & 0x3fff, w & 0x7ff
            if (w >> 27) & 3 == 2:
                yield i, reg, n
            i += 4 + 4 * n
        elif w >> 29 == 2:
            i += 4 + 4 * (w & 0x7ffffff)
        else:
            i += 4


def main(src, dst, value="0"):
    data = bytearray(open(src, "rb").read())
    # .bit header: a 2-byte length and that many bytes, 2 more bytes, then fields 'a'..'d' (a key
    # byte, a 2-byte length, text) and 'e' (a key byte, the 4-byte length of the data that follows).
    i = 2 + struct.unpack(">H", data[0:2])[0] + 2
    for key in b"abcd":
        if data[i] != key:
            sys.exit(f"{src}: not a .bit file (field {chr(key)!r} missing)")
        i += 3 + struct.unpack(">H", data[i + 1:i + 3])[0]
    if data[i] != ord("e"):
        sys.exit(f"{src}: not a .bit file (field 'e' missing)")
    e = i
    length = struct.unpack(">I", data[e + 1:e + 5])[0]
    if e + 5 + length != len(data):
        sys.exit(f"{src}: .bit header length {length} does not match the file")
    sync = data.index(SYNC)
    cor1 = None
    for off, reg, n in packets(data, sync + 4):
        if reg in (REG_CRC, REG_AXSS):
            sys.exit(f"{src}: already has a {'CRC' if reg == REG_CRC else 'AXSS'} write")
        if reg == REG_COR1 and cor1 is None:
            cor1 = off + 4 + 4 * n
        if reg == REG_FDRI:
            break
    if cor1 is None:
        sys.exit(f"{src}: no COR1 write before the frame data")
    data[cor1:cor1] = struct.pack(">II", AXSS_WRITE, int(value, 16))
    data[e + 1:e + 5] = struct.pack(">I", length + 8)
    open(dst, "wb").write(data)


if __name__ == "__main__":
    main(*sys.argv[1:])
