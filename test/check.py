#!/usr/bin/env python3
#
# Copyright (c) 2026, Kalopa Robotics Limited.  All rights reserved.
# See the LICENSE file for terms (BSD 3-Clause).
#
# Check the state a fakeboot.py device was left in.
#
#   check.py STATE CHIP [--hex FILE] [--log-has CMD...] [--log-lacks CMD...]
#            [--runs-app yes|no] [--vector-last]
#
import argparse
import json
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from fakeboot import CHIPS  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("state")
    ap.add_argument("chip", choices=CHIPS)
    ap.add_argument("--hex")
    ap.add_argument("--log-has", nargs="*", default=[])
    ap.add_argument("--log-lacks", nargs="*", default=[])
    ap.add_argument("--runs-app", choices=["yes", "no"])
    ap.add_argument("--vector-last", action="store_true")
    args = ap.parse_args()

    st = json.load(open(args.state))
    flash = bytes.fromhex(st["flash"])
    log = st["log"]
    if not flash:
        print("    kprog never connected to the device")
        return 1
    size, bstart, bcount, _, _, bottom = CHIPS[args.chip]
    errs = []

    # The bootstrap code must be untouched.
    for b in range(bstart, bstart + bcount):
        if any(flash[b * 128 + i] != (0x5A + i) & 0xFF for i in range(128)):
            errs.append("bootstrap block %02X was changed" % b)
    if args.hex:
        want = bytearray(b"\xff" * size)
        upper = 0
        for line in open(args.hex):
            raw = bytes.fromhex(line.strip()[1:])
            n, addr, typ = raw[0], (raw[1] << 8) | raw[2], raw[3]
            if typ == 4:
                upper = (raw[4] << 8) | raw[5]
            elif typ == 0 and upper == 0:
                want[addr:addr + n] = raw[4:4 + n]
        for b in range(size // 128):
            if bstart <= b < bstart + bcount:
                continue
            if flash[b * 128:(b + 1) * 128] != want[b * 128:(b + 1) * 128]:
                errs.append("block %02X doesn't match the HEX file" % b)
    for c in args.log_has:
        if c not in log:
            errs.append("device never saw %s" % c)
    for c in args.log_lacks:
        for e in log:
            if e.startswith(c):
                errs.append("device saw %s" % e)
                break
    if args.runs_app:
        vec = flash[bcount * 128 + 1] if bottom else flash[1]
        if (vec != 0xFF) != (args.runs_app == "yes"):
            errs.append("application %s run on reset" % ("would not" if args.runs_app == "yes" else "would"))
    if args.vector_last:
        vec = "%02X" % (bcount if bottom else 0)
        ep = [e for e in log if e[0] in "EP"]
        if not ep or ep[0] != "E" + vec or ep[-1] != "P" + vec:
            errs.append("vector block %s not erased first and programmed last: %s" % (vec, ep))
    for e in errs:
        print("    " + e)
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
