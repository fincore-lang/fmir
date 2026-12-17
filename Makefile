FINC ?= $(shell if [ -x /home/rossen/dev/fincore-lang/fincore/bin/finc ]; then echo /home/rossen/dev/fincore-lang/fincore/bin/finc; else echo finc; fi)

.PHONY: all build test host test-host clean

all: build test

build:
	mkdir -p bin
	$(FINC) build -o bin/fmir .

test:
	$(FINC) test -v ./softfloat
	$(FINC) test -v ./ir
	$(FINC) test -v ./eval
	$(FINC) test -v ./highmir
	$(FINC) test -v ./highmir/ints
	$(FINC) test -v ./highmir/wholes
	$(FINC) test -v ./highmir/floats
	$(FINC) test -v ./highmir/statics
	$(FINC) test -v ./highmir/objects
	$(FINC) test -v ./highmir/samples
	$(FINC) test -v ./highmir/methods
	$(FINC) test -v ./highmir/sexpr
	$(FINC) test -v ./blake3
	$(FINC) test -v ./store

# The SQLite host is a separate module, because it needs libsqlite3.
host:
	mkdir -p bin
	$(FINC) build -o bin/fmir-store ./host

test-host: host
	$(FINC) test -v ./host/sqlite
	bash host/check_kill.sh bin/fmir-store

clean:
	rm -rf bin
