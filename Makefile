.DEFAULT_GOAL := targets

CONFIG ?= config/routes.json
BASELINE ?= 12
DURATION ?= 60
RATE ?= 500
SEND ?= 0
DOC_INDEX := _build/midipatch.html
DOC_OPEN ?= open
DUNE := opam exec --switch=. -- dune
MIDIPATCH := $(DUNE) exec --display=quiet midipatch --

.PHONY: build doc doc-open test clean watch devices check routes run start benchmark stress help targets

build:
	$(DUNE) build

doc:
	$(DUNE) build @doc @doc-private
	@mkdir -p _build/reference
	@cp -Rf _build/default/_doc/_html/*@* _build/default/_doc/_html/odoc.support _build/default/_doc/_html/midipatch _build/reference/
	@opam exec --switch=. -- ocaml docs/site.ml
	@printf '%s\n' '<!doctype html><meta charset="utf-8"><meta http-equiv="refresh" content="0; url=reference/index.html"><a href="reference/index.html">midipatch</a>' > "$(DOC_INDEX)"
	@echo "Documentation: $(DOC_INDEX)"

doc-open: doc
	$(DOC_OPEN) "$(DOC_INDEX)"

test:
	$(DUNE) runtest --force

clean:
	$(DUNE) clean

watch:
	$(DUNE) build --watch

devices benchmark:
	@$(MIDIPATCH) $@

start:
	@$(MIDIPATCH) start $(if $(filter 1,$(DIAG)),--diagnostics) -c "$(CONFIG)" $(if $(filter 1,$(RUNLOOP)),--runloop,$(if $(filter 0,$(RUNLOOP)),--no-runloop)) $(if $(filter 1,$(PLAIN)),--plain) $(if $(filter 1,$(SINGLE_DOMAIN)),--single-domain)

check routes:
	@$(MIDIPATCH) $@ -c "$(CONFIG)"

stress:
	@$(MIDIPATCH) stress $(if $(TRACE_PID),--trace-pid "$(TRACE_PID)") -c "$(CONFIG)" --baseline "$(BASELINE)" \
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
	  'make doc       Generate the local HTML reference' \
	  'make doc-open  Build and open the reference in your browser' \
	  'make test      Run all tests, including cached tests' \
	  'make clean     Remove Dune build artifacts' \
	  'make watch     Rebuild on changes' \
	  'make devices   List CoreMIDI ports' \
	  'make check     Validate the configuration offline' \
	  'make routes    Check port availability without connecting' \
	  'make run       Start routing (4D TUI by default, RUNLOOP=0 for 3D, DIAG=1 for tracing, PLAIN=1 for logs, SINGLE_DOMAIN=1 for shared TUI)' \
	  'make benchmark Run the virtual MIDI benchmark' \
	  'make stress    Measure Clock (TRACE_PID=PID for diagnostics, SEND=1 sends CC 119 on channel 16)' \
	  'Override config/routes.json with CONFIG=path for check, routes, run and stress.'
