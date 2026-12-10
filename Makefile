FINC ?= $(shell if [ -x /home/rossen/dev/fincore-lang/fincore/bin/finc ]; then echo /home/rossen/dev/fincore-lang/fincore/bin/finc; else echo finc; fi)

.PHONY: all build test clean

all: build test

build:
	mkdir -p bin
	$(FINC) build -o bin/fmir .

test:
	$(FINC) test -v ./ir
	$(FINC) test -v ./eval
	$(FINC) test -v ./verify
	$(FINC) test -v ./opt
	$(FINC) test -v ./backend/x64
	$(FINC) test -v ./backend/wasm
	$(FINC) test -v ./backend/rp2040
	$(FINC) test -v ./backend/avr

clean:
	rm -rf bin
