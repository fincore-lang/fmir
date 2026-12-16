FINC ?= $(shell if [ -x /home/rossen/dev/fincore-lang/fincore/bin/finc ]; then echo /home/rossen/dev/fincore-lang/fincore/bin/finc; else echo finc; fi)

.PHONY: all build test clean

all: build test

build:
	mkdir -p bin
	$(FINC) build -o bin/fmir .

test:
	$(FINC) test -v ./ir
	$(FINC) test -v ./eval
	$(FINC) test -v ./highmir

clean:
	rm -rf bin
