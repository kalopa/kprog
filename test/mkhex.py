#!/usr/bin/env python3
#
# Copyright (c) 2026, Kalopa Robotics Limited.  All rights reserved.
# See the LICENSE file for terms (BSD 3-Clause).
#
# Make an Intel HEX test image: LEN bytes of pseudo-random "code" at
# BASE, starting with a jump (so the reset vector is never 0xFF), and
# optionally an EEPROM record as avr-objcopy would add.
#
#   mkhex.py BASE LEN SEED [--eeprom] > file.hex
#
import argparse
import random


def record(addr, typ, data):
    raw = bytes([len(data), (addr >> 8) & 0xFF, addr & 0xFF, typ]) + bytes(data)
    return ":%s%02X" % (raw.hex().upper(), (-sum(raw)) & 0xFF)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("base", type=lambda s: int(s, 0))
    ap.add_argument("length", type=lambda s: int(s, 0))
    ap.add_argument("seed", type=int)
    ap.add_argument("--eeprom", action="store_true")
    args = ap.parse_args()

    rnd = random.Random(args.seed)
    data = bytearray(rnd.randrange(256) for _ in range(args.length))
    data[0:4] = b"\x0c\x94\x34\x00"         # jmp 0x68
    # Leave a run of 0xFF in the middle, so the erase-only path is used.
    if args.length > 1024:
        data[512:768] = b"\xff" * 256
    for off in range(0, len(data), 16):
        print(record(args.base + off, 0, data[off:off + 16]))
    if args.eeprom:
        print(record(0, 4, [0x00, 0x81]))   # 0x810000: EEPROM
        print(record(0, 0, [1, 2, 3, 4]))
        print(record(0, 4, [0x00, 0x00]))
    print(":00000001FF")


if __name__ == "__main__":
    main()
