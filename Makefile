.DEFAULT_GOAL := targets

CONFIG ?= config/routes.json
DUNE := opam exec --switch=. -- dune
MIDIPATCH := $(DUNE) exec midipatch --

.PHONY: build test clean watch devices check routes run start benchmark help targets

build:
	$(DUNE) build

test:
	$(DUNE) runtest --force

clean:
	$(DUNE) clean

watch:
	$(DUNE) build --watch

devices benchmark:
	$(MIDIPATCH) $@

check routes start:
	$(MIDIPATCH) $@ -c "$(CONFIG)"

run: start

help:
	@$(MIDIPATCH) --help=plain

targets:
	@printf '%s\n' \
	  'make           List Make targets' \
	  'make help      Show midipatch CLI help' \
	  'make build     Build the project' \
	  'make test      Run all tests, including cached tests' \
	  'make clean     Remove Dune build artifacts' \
	  'make watch     Rebuild on changes' \
	  'make devices   List CoreMIDI ports' \
	  'make check     Validate the configuration offline' \
	  'make routes    Check port availability without connecting' \
	  'make run       Start routing in the foreground (alias: start)' \
	  'make benchmark Run the virtual MIDI benchmark' \
	  'Override config/routes.json with CONFIG=path for check, routes and run.'
