#
# Copyright (c) 2021-26, Kalopa Robotics Limited.  All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
#
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
#
# 2. Redistributions in binary form must reproduce the above
#    copyright notice, this list of conditions and the following
#    disclaimer in the documentation and/or other materials provided
#    with the distribution.
#
# 3. Neither the name of the copyright holder nor the names of its
#    contributors may be used to endorse or promote products derived
#    from this software without specific prior written permission.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
# "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT
# NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
# FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT
# SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY
# DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
# DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE
# GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
# INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
# WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
# NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
# THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
#
# kprog - `make` builds it, `make help` lists everything else.
#
SRCS=	main.c device.c intel.c serial.c tcp.c memory.c
OBJS=	$(SRCS:.c=.o)
BIN=	kprog

# The version comes from the latest vX.Y.Z tag (1.2.0, or 1.2.0+3.gabc1234
# three commits on); with no tag yet it is 0.0~git<date>.<commit>, which
# sorts before any release.
COMMIT	?= $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
VERSION	?= $(or $(shell git describe --tags --match 'v[0-9]*' 2>/dev/null | sed -E 's/^v//; s/-([0-9]+)-g/+\1.g/'),0.0~git$(shell date -u +%Y%m%d).$(COMMIT))

CFLAGS	?= -Wall -O2
override CPPFLAGS += -DVERSION='"$(VERSION)"'

PREFIX	?= /usr/local
BINDIR	?= $(PREFIX)/bin
MANDIR	?= $(PREFIX)/share/man/man1

.PHONY: all
all:	$(BIN) ## Build kprog (the default)

$(BIN):	$(OBJS)
	$(CC) $(LDFLAGS) -o $(BIN) $(OBJS)

$(OBJS): kprog.h Makefile

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

.PHONY: install
install: $(BIN) ## Install into $(PREFIX) (use DESTDIR to stage it)
	install -d $(DESTDIR)$(BINDIR) $(DESTDIR)$(MANDIR)
	install -m 0755 $(BIN) $(DESTDIR)$(BINDIR)/$(BIN)
	install -m 0644 kprog.1 $(DESTDIR)$(MANDIR)/kprog.1

.PHONY: test
test: $(BIN) ## Program a fake ATmega328P and ATtiny1626 (needs python3)
	test/run.sh ./$(BIN)

# Debian packages, one per architecture, each built with that
# architecture's cross compiler: on Debian/Ubuntu,
#   sudo apt install gcc-aarch64-linux-gnu gcc-arm-linux-gnueabihf
# Those cross compilers target ARMv7, so the armhf package runs on a
# Pi 2 or later (or a Zero 2) with a 32-bit OS, but not on a Pi 1 or
# Zero; use arm64 where you can, or point CC_armhf at an ARMv6
# toolchain.
DEB_ARCHES  ?= arm64 armhf amd64
DEB_VERSION ?= $(VERSION)
DEB_CFLAGS  ?= -Wall -O2 -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIE -pie -Wl,-z,relro,-z,now -s
MAINTAINER  ?= Kalopa Robotics Limited <info@kalopa.com>
CC_amd64    ?= x86_64-linux-gnu-gcc
CC_arm64    ?= aarch64-linux-gnu-gcc
CC_armhf    ?= arm-linux-gnueabihf-gcc

# Publishing is configured per site, in local.mk (not in git):
#   SIGNING_KEY  = the gpg key that signs the apt repository
#   KUBE_CONTEXT = kubectl context of the cluster serving the repository
#   KUBE_NS      = its namespace
#   KUBE_TARGET  = the workload to exec into, e.g. deploy/download
#   DPKG_DIR     = the repository's directory inside it
-include local.mk
PUBLISH_VARS := SIGNING_KEY KUBE_CONTEXT KUBE_NS KUBE_TARGET DPKG_DIR
export KUBE_CONTEXT KUBE_NS KUBE_TARGET DPKG_DIR

.PHONY: deb
deb: ## Build .deb packages for $(DEB_ARCHES) into ./bin/deb
	@mkdir -p bin/deb && rm -f bin/deb/*.deb bin/deb/SHA256SUMS
	@for a in $(DEB_ARCHES); do \
		case $$a in \
		amd64) cc="$(CC_amd64)" ;; \
		arm64) cc="$(CC_arm64)" ;; \
		armhf) cc="$(CC_armhf)" ;; \
		*) echo "unknown arch $$a" >&2; exit 1 ;; \
		esac; \
		command -v $$cc >/dev/null || { echo "deb: $$cc is needed to build for $$a (see the Makefile)" >&2; exit 1; }; \
		$$cc $(DEB_CFLAGS) -DVERSION='"$(DEB_VERSION)"' -o bin/deb/$(BIN)-$$a $(SRCS) || exit 1; \
		packaging/deb/build.sh $$a "$(DEB_VERSION)" "$(MAINTAINER)" bin/deb/$(BIN)-$$a bin/deb || exit 1; \
		rm bin/deb/$(BIN)-$$a; \
	done

# Only a clean checkout of a pushed vX.Y.Z tag is published.
.PHONY: publish
publish: ## Release the current tag: GitHub release, plus the apt repository (see local.mk)
	$(foreach v,$(PUBLISH_VARS),$(if $($(v)),,$(error publish: set $(v) in local.mk (see the Makefile))))
	@test -z "$$(git status --porcelain)" || { echo 'publish: the working tree is not clean' >&2; exit 1; }
	@tag=$$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null) || \
		{ echo 'publish: HEAD is not a vX.Y.Z tag' >&2; exit 1; }; \
	git ls-remote --exit-code --tags origin "$$tag" >/dev/null || \
		{ echo "publish: push the tag first: git push origin $$tag" >&2; exit 1; }; \
	$(MAKE) clean && $(MAKE) test deb && packaging/apt/publish.sh "$$tag" "$(SIGNING_KEY)"

.PHONY: clean
clean: ## Remove build artefacts
	rm -f $(OBJS) $(BIN)
	rm -rf bin
