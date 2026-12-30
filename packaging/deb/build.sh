#!/bin/sh
#
# Copyright (c) 2026, Kalopa Robotics Limited.  All rights reserved.
# See the LICENSE file for terms (BSD 3-Clause).
#
# Build one .deb from an already-built binary. Called by `make deb`:
#   build.sh <debian-arch> <version> <maintainer> <binary> <out-dir>
# Needs only dpkg-deb and readelf, which every Debian and Ubuntu
# machine has.
#
set -eu

arch=$1 version=$2 maintainer=$3 binary=$4 out=$5
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../.." && pwd)
pkg=kprog
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
chmod 0755 "$root" # mktemp makes it 0700, which would become the mode of /

install -D -m 0755 "$binary" "$root/usr/bin/kprog"
install -D -m 0644 "$here/copyright" "$root/usr/share/doc/$pkg/copyright"
install -D -m 0644 "$top/README.md" "$root/usr/share/doc/$pkg/README.md"
mkdir -p "$root/usr/share/man/man1"
gzip -9n < "$top/kprog.1" > "$root/usr/share/man/man1/kprog.1.gz"
chmod 0644 "$root/usr/share/man/man1/kprog.1.gz"

# The only library is the C library: depend on the newest symbol
# version the binary actually uses (readelf reads any architecture).
glibc=$(readelf -W --dyn-syms "$binary" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -1)
[ -n "$glibc" ] || { echo "build.sh: $binary uses no glibc symbols?" >&2; exit 1; }

mkdir -p "$root/DEBIAN"
size=$(du -sk "$root" | cut -f1)
sed -e "s|@VERSION@|$version|" -e "s|@ARCH@|$arch|" \
    -e "s|@MAINTAINER@|$maintainer|" -e "s|@SIZE@|$size|" \
    -e "s|@DEPENDS@|libc6 (>= $glibc)|" \
    "$here/control.in" > "$root/DEBIAN/control"

mkdir -p "$out"
dpkg-deb --root-owner-group -Zxz --build "$root" "$out/${pkg}_${version}_${arch}.deb" >/dev/null
echo "$out/${pkg}_${version}_${arch}.deb"
