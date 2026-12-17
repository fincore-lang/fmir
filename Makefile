ZIG ?= $(shell if command -v mise >/dev/null 2>&1; then echo "mise x zig@0.17.1 -- zig"; else echo zig; fi)
ECOSYSTEM ?= ../ecosystem

.PHONY: all build test clean

all: build test

build:
	$(ZIG) build-exe tools/fms2zig/main.zig -femit-bin=tools/fms2zig/fms2zig

test:
	python3 $(ECOSYSTEM)/selfhost/check.py

clean:
	rm -rf bin tools/fms2zig/fms2zig
