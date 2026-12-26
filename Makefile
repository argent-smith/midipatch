.DEFAULT_GOAL := targets

CONFIG ?= config/routes.json
BASELINE ?= 12
DURATION ?= 60
RATE ?= 500
SEND ?= 0
DUNE := opam exec --switch=. -- dune
MIDIPATCH := $(DUNE) exec --display=quiet midipatch --

.PHONY: build test clean watch devices check routes run start benchmark stress help targets

build:
	$(DUNE) build

test:
	$(DUNE) runtest --force

clean:
	$(DUNE) clean

watch:
	$(DUNE) build --watch

devices benchmark:
	@$(MIDIPATCH) $@

start:
	@$(MIDIPATCH) start -c "$(CONFIG)" $(if $(filter 1,$(PLAIN)),--plain) $(if $(filter 1,$(SINGLE_DOMAIN)),--single-domain)

check routes:
	@$(MIDIPATCH) $@ -c "$(CONFIG)"

stress:
	@$(MIDIPATCH) stress -c "$(CONFIG)" --baseline "$(BASELINE)" \
	  --duration "$(DURATION)" --rate "$(RATE)" \
	  $(if $(filter 1,$(SEND)),--send) \
	  $(if $(RESPONSE_CHANNEL),--response-channel "$(RESPONSE_CHANNEL)")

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
	  'make run       Start routing (PLAIN=1 for logs, SINGLE_DOMAIN=1 for shared TUI)' \
	  'make benchmark Run the virtual MIDI benchmark' \
	  'make stress    Measure Clock (SEND=1 sends CC 119 on channel 16)' \
	  'Override config/routes.json with CONFIG=path for check, routes, run and stress.'
