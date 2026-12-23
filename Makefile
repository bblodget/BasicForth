# BasicForth — Top-level Build
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Dispatches to architecture-specific Makefiles.

ARCH_DIRS = src/arch/arm64 src/arch/x86

HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_ARCH),aarch64)
    NATIVE := arm64
else
    NATIVE := x86
endif

# Install location. PREFIX is where it goes; DESTDIR is the staging root a
# package build prepends without changing the paths compiled into anything —
# nothing is compiled in here, but packagers expect the knob and it costs one
# variable. `make install PREFIX=~/.local` needs no root.
PREFIX  ?= /usr/local
DESTDIR ?=

bindir   = $(DESTDIR)$(PREFIX)/bin
sharedir = $(DESTDIR)$(PREFIX)/share/basicforth

.PHONY: all arm64 x86 test test-arm64 test-x86 \
        run run-x86 run-arm64 \
        run-test run-test-x86 run-test-arm64 \
        run-integration run-integration-x86 run-integration-arm64 \
        run-pty run-pty-x86 run-pty-arm64 \
        run-lessons run-lessons-x86 run-lessons-arm64 \
        run-standard run-standard-x86 run-standard-arm64 run-selftest \
        gates gates-all coverage \
        install uninstall \
        clean help

# Default: build native architecture
$(NATIVE):

all: arm64 x86

arm64:
	$(MAKE) -C src/arch/arm64

x86:
	$(MAKE) -C src/arch/x86

test-x86:
	$(MAKE) -C src/arch/x86 test

test-arm64:
	$(MAKE) -C src/arch/arm64 test

run-x86:
	$(MAKE) -C src/arch/x86 run

run-arm64:
	$(MAKE) -C src/arch/arm64 run

run-test-x86:
	$(MAKE) -C src/arch/x86 run-test

run-test-arm64:
	$(MAKE) -C src/arch/arm64 run-test

test:
	$(MAKE) -C src/arch/$(NATIVE) test

run:
	$(MAKE) -C src/arch/$(NATIVE) run

run-test:
	$(MAKE) -C src/arch/$(NATIVE) run-test

run-integration-x86:
	$(MAKE) -C src/arch/x86 run-integration

run-integration-arm64:
	$(MAKE) -C src/arch/arm64 run-integration

run-integration:
	$(MAKE) -C src/arch/$(NATIVE) run-integration

run-pty-x86:
	$(MAKE) -C src/arch/x86 run-pty

run-pty-arm64:
	$(MAKE) -C src/arch/arm64 run-pty

run-pty:
	$(MAKE) -C src/arch/$(NATIVE) run-pty

run-lessons-x86:
	$(MAKE) -C src/arch/x86 run-lessons

run-lessons-arm64:
	$(MAKE) -C src/arch/arm64 run-lessons

run-lessons:
	$(MAKE) -C src/arch/$(NATIVE) run-lessons

run-standard-x86:
	$(MAKE) -C src/arch/x86 run-standard

run-standard-arm64:
	$(MAKE) -C src/arch/arm64 run-standard

run-standard:
	$(MAKE) -C src/arch/$(NATIVE) run-standard

# The test tools checked against stand-in Forths: the standard runner and the
# benchmark script. Neither needs a build, so there is one target for both
# architectures.
run-selftest:
	python3 tests/test_standard_selftest.py
	python3 tests/bench/test_run.py

# Which Forth 2012 words the native build defines. A report, not a gate, so it
# is not part of `gates`. core.fs is read straight from src/forth.
coverage: $(NATIVE)
	BASICFORTH_PATH="$(CURDIR)/src/forth" \
	    python3 tests/standard_coverage.py --forth src/arch/$(NATIVE)/basicforth

# The checks a branch passes before it merges. The suites read BASICFORTH_PATH,
# BASICFORTH_DOCS and BASICFORTH_OPTIMIZE when they are set, and a gate that
# passes only in the shell of whoever ran it is not a gate, so all three are
# cleared here.
# gates-all adds the ARM64 suites under qemu, for a change to a .s file or to
# core.fs; on an ARM64 host the native run already is that, so it adds nothing.
#
# One suite to a recipe line, never several goals to one $(MAKE): under
# `make -j` the goals of a single sub-make run at once, each in its own
# make in the same arch directory, and they race to build the binary they
# share (seen: two of four fail on version.inc from a clean tree). Recipe
# lines run in order whatever -j says.
#
# The integration, lessons and standard suites run twice, the second time
# with the compiler's optimizations off. Each prints which mode it is in, and says it
# again beside its counts.
GATE_ENV = env -u BASICFORTH_PATH -u BASICFORTH_DOCS -u BASICFORTH_OPTIMIZE
GATE_ENV_OFF = $(GATE_ENV) BASICFORTH_OPTIMIZE=0

gates:
	$(GATE_ENV) $(MAKE) run-test
	$(GATE_ENV) $(MAKE) run-integration
	$(GATE_ENV) $(MAKE) run-pty
	$(GATE_ENV) $(MAKE) run-lessons
	$(GATE_ENV) $(MAKE) run-standard
	$(GATE_ENV) $(MAKE) run-selftest
	$(GATE_ENV_OFF) $(MAKE) run-integration
	$(GATE_ENV_OFF) $(MAKE) run-lessons
	$(GATE_ENV_OFF) $(MAKE) run-standard

ifeq ($(NATIVE),x86)
gates-all: gates
	$(GATE_ENV) $(MAKE) run-test-arm64
	$(GATE_ENV) $(MAKE) run-integration-arm64
	$(GATE_ENV) $(MAKE) run-pty-arm64
	$(GATE_ENV) $(MAKE) run-lessons-arm64
	$(GATE_ENV) $(MAKE) run-standard-arm64
	$(GATE_ENV_OFF) $(MAKE) run-integration-arm64
	$(GATE_ENV_OFF) $(MAKE) run-lessons-arm64
	$(GATE_ENV_OFF) $(MAKE) run-standard-arm64
else
gates-all: gates
endif

# The layout here is not free-form: the binary derives BASICFORTH_PATH and
# BASICFORTH_DOCS from its own location as <prefix>/share/basicforth/{forth,
# examples,docs/...} when the environment does not set them (see
# derive_install_paths in main.s). Change one and the other must follow — the
# install test in tests/test_integration.sh checks the pair, so a drift shows
# up as a failure rather than as a silent "(BASICFORTH_DOCS not set)".
# ARCH defaults to this machine's. The integration suite overrides it so the
# ARM64 run installs the ARM64 binary it is actually testing, rather than
# whatever the host happens to be — otherwise the cross-compiled suite would
# quietly verify the x86 build twice and the ARM64 derivation never at all.
ARCH ?= $(NATIVE)

install: $(ARCH)
	install -d $(bindir) $(sharedir)/forth $(sharedir)/examples \
	           $(sharedir)/docs/Language-Reference \
	           $(sharedir)/docs/Tutorials $(sharedir)/docs/Guides
	install -m 755 src/arch/$(ARCH)/basicforth   $(bindir)/basicforth
	install -m 755 bin/chip                      $(bindir)/chip
	install -m 644 src/forth/*.fs                $(sharedir)/forth/
	install -m 644 examples/*                    $(sharedir)/examples/
	install -m 644 docs/Language-Reference/*.md  $(sharedir)/docs/Language-Reference/
	install -m 644 docs/Tutorials/*.md           $(sharedir)/docs/Tutorials/
	install -m 644 docs/Guides/*.md              $(sharedir)/docs/Guides/
	@echo
	@echo "Installed to $(DESTDIR)$(PREFIX):"
	@echo "  $(bindir)/basicforth"
	@echo "  $(bindir)/chip"
	@echo "  $(sharedir)/{forth,examples,docs}"
	@echo
	@# Only worth saying when it is actually true. ~/.local/bin is the common
	@# case for a no-root install and is often absent from PATH, which turns a
	@# correct install into "command not found" with nothing pointing at why.
	@case ":$$PATH:" in \
	  *":$(PREFIX)/bin:"*) echo "Run 'basicforth' to start." ;; \
	  *) echo "$(PREFIX)/bin is not on your PATH. To fix it for new shells:" ; \
	     echo "    echo 'export PATH=\"$(PREFIX)/bin:\$$PATH\"' >> ~/.bashrc" ; \
	     echo "  or run it by full path: $(PREFIX)/bin/basicforth" ;; \
	esac

uninstall:
	rm -f $(bindir)/basicforth $(bindir)/chip
	rm -rf $(sharedir)
	@echo "Removed $(bindir)/basicforth, $(bindir)/chip and $(sharedir)"

clean:
	@for dir in $(ARCH_DIRS); do $(MAKE) -C $$dir clean; done

help:
	@echo "BasicForth Build System"
	@echo ""
	@echo "Native architecture: $(NATIVE)"
	@echo ""
	@echo "Build:"
	@echo "  make                 Build basicforth for native arch ($(NATIVE))"
	@echo "  make all             Build all architectures"
	@echo "  make x86             Build x86-64 binary"
	@echo "  make arm64           Build ARM64 binary (cross-compile or native)"
	@echo "  make test            Build unit test for native arch"
	@echo "  make test-x86        Build x86-64 unit test"
	@echo "  make test-arm64      Build ARM64 unit test"
	@echo ""
	@echo "Run:"
	@echo "  make run             Run basicforth for native arch"
	@echo "  make run-x86         Run x86-64 binary interactively"
	@echo "  make run-arm64       Run ARM64 binary interactively"
	@echo "  make run-test        Run unit test for native arch"
	@echo "  make run-test-x86    Run x86-64 unit test"
	@echo "  make run-test-arm64  Run ARM64 unit test"
	@echo "  make run-integration Run integration tests for native arch"
	@echo "  make run-pty         Run line-editor PTY tests (scrolling) for native arch"
	@echo "  make run-lessons     Replay the docs/Tutorials lessons and examples"
	@echo "  make run-standard    Run the standard core tests against the list of expected failures"
	@echo "  make gates           The five suites, environment cleared: run before a merge."
	@echo "                       Integration, lessons and standard run again with optimizations off"
	@echo "  make gates-all       gates, plus the ARM64 suites under qemu"
	@echo "  make coverage        Report which standard Forth words are defined"
	@echo ""
	@echo "Install:"
	@echo "  make install         Install to $(PREFIX) (override: PREFIX=~/.local)"
	@echo "  make uninstall       Remove an installation from $(PREFIX) (use the PREFIX you installed with)"
	@echo ""
	@echo "Other:"
	@echo "  make clean           Remove build artifacts for all architectures"
	@echo "  make help            Show this help"
