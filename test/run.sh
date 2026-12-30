#!/bin/sh
#
# Copyright (c) 2026, Kalopa Robotics Limited.  All rights reserved.
# See the LICENSE file for terms (BSD 3-Clause).
#
# Run kprog against fake bootstrap devices (fakeboot.py) and check what
# it did to them. Called by `make test`:
#   run.sh <kprog-binary>
#
set -u

kprog=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0 fail=0

# t <name> <expected kprog exit> <fakeboot args> -- <kprog args> -- <check args>
t() {
	name=$1 want=$2; shift 2
	fb="" kp="" ck=""
	while [ "$1" != -- ]; do fb="$fb $1"; shift; done; shift
	while [ "$1" != -- ]; do kp="$kp $1"; shift; done; shift
	ck="$*"
	rm -f "$tmp/port" "$tmp/state.json"
	python3 "$here/fakeboot.py" --state "$tmp/state.json" $fb > "$tmp/port" &
	fbpid=$!
	for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$tmp/port" ] && break; sleep 0.2; done
	timeout 120 "$kprog" -d "127.0.0.1:$(cat "$tmp/port")" $kp > "$tmp/out" 2>&1
	got=$?
	# If kprog never connected, the fake device is still waiting for it.
	for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 $fbpid 2>/dev/null || break; sleep 0.2; done
	kill $fbpid 2>/dev/null
	wait $fbpid 2>/dev/null
	[ -s "$tmp/state.json" ] || echo '{"flash": "", "log": [], "app_runs": null}' > "$tmp/state.json"
	ok=1
	[ "$got" = "$want" ] || { echo "    kprog exited $got, wanted $want"; ok=0; }
	python3 "$here/check.py" "$tmp/state.json" $ck || ok=0
	case "$name" in *WARN*) grep -q WARNING "$tmp/out" || { echo "    no WARNING"; ok=0; } ;; esac
	if [ $ok = 1 ]; then
		echo "ok   $name"; pass=$((pass + 1))
	else
		echo "FAIL $name"; sed 's/^/    | /' "$tmp/out" | tail -15; fail=$((fail + 1))
	fi
}

python3 "$here/mkhex.py" 0x200 3000 1 > "$tmp/tiny.hex"
python3 "$here/mkhex.py" 0x200 3000 2 > "$tmp/tiny2.hex"
python3 "$here/mkhex.py" 0x0000 600 3 > "$tmp/tinyboot.hex"
python3 "$here/mkhex.py" 0x3f00 512 4 > "$tmp/tinybig.hex"
python3 "$here/mkhex.py" 0x0000 5000 5 --eeprom > "$tmp/mega.hex"

t "ATtiny1626 from a chatty app, SP with a B in it" 0 \
	--chip attiny1626 --app --sp 3FB9 -- "$tmp/tiny.hex" -- \
	attiny1626 --hex "$tmp/tiny.hex" --log-has R --runs-app yes --vector-last
t "ATtiny1626 already up to date" 0 \
	--chip attiny1626 --initial "$tmp/tiny.hex" -- "$tmp/tiny.hex" -- \
	attiny1626 --hex "$tmp/tiny.hex" --log-lacks E P --log-has R
t "ATtiny1626 new image over an old one" 0 \
	--chip attiny1626 --app --initial "$tmp/tiny.hex" -- "$tmp/tiny2.hex" -- \
	attiny1626 --hex "$tmp/tiny2.hex" --runs-app yes --vector-last
t "ATtiny1626 link cut mid-update stays in the bootstrap" 1 \
	--chip attiny1626 --initial "$tmp/tiny.hex" --die-after 5 -- "$tmp/tiny2.hex" -- \
	attiny1626 --runs-app no
t "ATtiny1626 -n leaves it in the bootstrap" 0 \
	--chip attiny1626 -- -n "$tmp/tiny.hex" -- \
	attiny1626 --hex "$tmp/tiny.hex" --log-lacks R
t "ATtiny1626 HEX file too big for 16K" 1 \
	--chip attiny1626 -- "$tmp/tinybig.hex" -- \
	attiny1626 --log-lacks E P
t "ATtiny1626 WARNING for data in the boot area" 0 \
	--chip attiny1626 -- "$tmp/tinyboot.hex" -- \
	attiny1626 --hex "$tmp/tinyboot.hex" --runs-app yes
t "ATmega328P (BOOTv3) with EEPROM records" 0 \
	--chip atmega328p --app --sp 08B7 -- "$tmp/mega.hex" -- \
	atmega328p --hex "$tmp/mega.hex" --log-has R --runs-app yes
t "ATmega328P (BOOTv2) at the prompt, binary boot string" 0 \
	--chip atmega328p-v2 -- -b '\x7e\x01\x7f' "$tmp/mega.hex" -- \
	atmega328p-v2 --hex "$tmp/mega.hex" --log-has R
t "ATmega328P binary boot string from the app" 0 \
	--chip atmega328p --app --trigger '\x7e\x01\x7f' -- -b '\x7e\x01\x7f' "$tmp/mega.hex" -- \
	atmega328p --hex "$tmp/mega.hex"

echo "$pass passed, $fail failed"
[ $fail = 0 ]
