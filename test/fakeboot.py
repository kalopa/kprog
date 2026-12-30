#!/usr/bin/env python3
#
# Copyright (c) 2026, Kalopa Robotics Limited.  All rights reserved.
# See the LICENSE file for terms (BSD 3-Clause).
#
# A fake AVR running the libavr bootstrap code (bootstrap.S), on a TCP
# port, so kprog can be tested without any hardware. It follows the
# assembler closely: the stack pointer and banner on entry, CR/LF line
# endings, upper-casing of input, ^E ignored, backslash restarting the
# bootstrap, the boot blocks refusing E/P, and (on the classic ATmega)
# P only able to clear bits, so a missing erase shows up.
#
#   fakeboot.py --chip attiny1626 --state out.json [options]
#
# It serves one connection, then writes its final state (flash image,
# whether it would now run the application, the commands it saw) to
# the --state file as JSON, for test/run.sh to check.
#
import argparse
import json
import socket
import sys

CHIPS = {
    # name: (flash bytes, first boot block, boot blocks, page size, banner version, bottom boot)
    "attiny1626": (16384, 0x00, 4, 64, 3, True),
    "atmega328p": (32768, 0xFC, 4, 128, 3, False),
    "atmega328p-v2": (32768, 0xFC, 4, 128, 2, False),
}


class Restart(Exception):
    """A backslash arrived: the bootstrap jumps back to its start."""


class Device:
    def __init__(self, args, conn):
        (self.size, self.boot_start, self.boot_count, self.page,
         self.version, self.bottom) = CHIPS[args.chip]
        self.conn = conn
        self.args = args
        self.flash = bytearray(b"\xff" * self.size)
        for b in range(self.boot_start, self.boot_start + self.boot_count):
            for i in range(128):
                self.flash[b * 128 + i] = (0x5A + i) & 0xFF   # "bootstrap code"
        if args.initial:
            self.load_hex(args.initial)
        self.membuf = bytearray(b"\xff" * 128)
        self.sp = args.sp
        self.log = []
        self.programmed = 0
        self.in_app = args.app

    def load_hex(self, path):
        with open(path) as fp:
            for line in fp:
                line = line.strip()
                if not line.startswith(":"):
                    continue
                raw = bytes.fromhex(line[1:])
                n, addr, typ = raw[0], (raw[1] << 8) | raw[2], raw[3]
                if typ == 0:
                    self.flash[addr:addr + n] = raw[4:4 + n]

    # --- serial port ---
    def out(self, s):
        self.conn.sendall(s.replace("\n", "\r\n").encode())

    def raw_in(self):
        b = self.conn.recv(1)
        if not b:
            raise EOFError
        return b[0]

    def ser_in(self):
        while True:
            c = self.raw_in()
            if ord("a") <= c <= ord("z"):
                c -= 32
            if c == 5:
                continue
            if c == ord("\\"):
                raise Restart
            return chr(c)

    def hex4(self):
        c = self.ser_in()
        if "0" <= c <= "9":
            return ord(c) - 48, True
        if "A" <= c <= "F":
            return ord(c) - 55, True
        return 0, False

    def hex8(self):
        hi, ok = self.hex4()
        if not ok:
            return 0, False
        lo, ok = self.hex4()
        return (hi << 4) | lo, ok

    def blk_conv(self):
        blk, ok = self.hex8()
        if not ok:
            return None
        if self.boot_start <= blk < self.boot_start + self.boot_count:
            return None
        if blk >= self.size // 128:
            return None
        return blk * 128

    # --- the running application ---
    def app(self):
        """Chatter (or binary packets) until the boot string arrives."""
        trigger = self.args.trigger.encode("latin-1").decode("unicode_escape").encode("latin-1")
        seen = b""
        self.conn.settimeout(0.05)
        while True:
            try:
                b = self.conn.recv(1)
                if not b:
                    raise EOFError
                seen = (seen + b)[-len(trigger):]
                if seen == trigger:
                    break
            except socket.timeout:
                # A chatty application. Include a few bootstrap-like
                # characters to make sure kprog isn't fooled.
                self.conn.sendall(b"app: B@-BOOT running\r\n")
        self.conn.settimeout(None)
        self.in_app = False

    # --- the bootstrap ---
    def banner(self):
        self.out("%04X" % self.sp)
        if self.version == 2:
            self.out("\nBOOTv2")
        else:
            self.out("\nBOOTv3 %02X %02X %02X" % (self.size // 1024, self.boot_start, self.boot_count))

    def reset(self):
        """'R' - jump to zero. Report whether the application would run."""
        if self.bottom:
            vec = self.flash[self.boot_count * 128 + 1]
        else:
            vec = self.flash[1]
        self.log.append("R")
        return vec != 0xFF

    def run(self):
        if self.in_app:
            self.app()
        while True:
            try:
                self.banner()
                self.mloop()
                return
            except Restart:
                self.sp -= 2        # bootstrap.S doesn't reset SP if the USART is on

    def mloop(self):
        good = False
        while True:
            if good:
                self.out("+")
            good = False
            self.out("\n@")
            c = self.ser_in()
            if c == "\r":
                continue
            self.log.append(c)
            if c == "R":
                self.app_runs = self.reset()
                return
            if c == "D":
                pg, ok = self.hex8()
                if not ok:
                    self.out("-")
                    continue
                addr = (pg << 8) % self.size
                for _ in range(16):
                    self.out("P%04X" % addr + "".join(" %02X" % self.flash[addr + i] for i in range(16)) + "\n")
                    addr += 16
                good = True
                continue
            if c == "M" and not self.bottom:
                for line in range(8):
                    self.out("M%02X" % (line * 16) + "".join(" %02X" % b for b in self.membuf[line * 16:line * 16 + 16]) + "\n")
                good = True
                continue
            if "0" <= c <= "7":
                off = (ord(c) - 48) * 16
                bad = False
                for i in range(16):
                    v, _ = self.hex8()          # (bootstrap.S doesn't check this)
                    self.membuf[off + i] = v
                    if self.ser_in() != ".":
                        bad = True
                        break
                if bad:
                    self.out("-")
                    continue
                good = True
                continue
            if c == "E" or c == "P":
                addr = self.blk_conv()
                if addr is None:
                    self.out("-")
                    continue
                self.log[-1] = "%s%02X" % (c, addr // 128)
                if c == "E":
                    self.flash[addr:addr + 128] = b"\xff" * 128
                elif self.bottom:
                    # NVMCTRL erase-and-write page.
                    self.flash[addr:addr + 128] = self.membuf
                else:
                    # SPM page write: can only clear bits.
                    for i in range(128):
                        self.flash[addr + i] &= self.membuf[i]
                if c == "P":
                    self.programmed += 1
                    if self.args.die_after and self.programmed >= self.args.die_after:
                        raise EOFError      # power cut / link lost
                good = True
                continue
            self.out("-")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chip", choices=CHIPS, required=True)
    ap.add_argument("--port", type=int, default=0, help="TCP port (default: any, printed on stdout)")
    ap.add_argument("--state", required=True)
    ap.add_argument("--sp", type=lambda s: int(s, 16), default=0x3FB9)
    ap.add_argument("--app", action="store_true", help="start in the application")
    ap.add_argument("--trigger", default="\\x05\\\\", help="boot string the application obeys")
    ap.add_argument("--initial", help="HEX file already in flash")
    ap.add_argument("--die-after", type=int, default=0, help="drop the link after N P commands")
    args = ap.parse_args()

    ls = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    ls.bind(("127.0.0.1", args.port))
    ls.listen(1)
    print(ls.getsockname()[1], flush=True)
    conn, _ = ls.accept()
    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    dev = Device(args, conn)
    dev.app_runs = None
    try:
        dev.run()
    except (EOFError, ConnectionError):
        pass
    try:
        conn.close()
    except OSError:
        pass
    with open(args.state, "w") as fp:
        json.dump({"flash": dev.flash.hex(), "log": dev.log, "app_runs": dev.app_runs}, fp)


if __name__ == "__main__":
    sys.exit(main())
