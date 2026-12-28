# Building and developing midipatch

[Project overview](../README.md) · [Quick Start](quick-start.md)

## Build and test

Use OCaml 5.4 or later with Eio 1.7 or later.
Run these commands in fish from the project root. Skip the first command
if the local `_opam` switch already exists.

```fish
opam switch create . ocaml-base-compiler.5.5.2 --no-install --no-switch
eval (opam env --switch=. --set-switch --shell=fish)
opam install . --deps-only --with-test
make build
make test
```

Run `make` to list targets and `make help` for the midipatch CLI manual.
Use `make build` to compile the project. Make uses the local switch even in
a fresh shell. Run `make clean` to remove build artifacts while keeping the
switch and your configuration.

## Continuous integration and releases

[GitHub Actions](https://github.com/argent-smith/midipatch/actions)
checks pull requests, pushes to main and manual runs on macOS 26 with
Apple Silicon and OCaml 5.5.2. It builds the CLI and API reference,
checks formatting, Markdown and generated opam metadata, and runs the
hardware-independent tests. It does not start the MIDI router.

Each successful build keeps the CLI archive, offline documentation and
SHA-256 checksums for 14 days. Run `shasum -a 256 -c SHA256SUMS` in the
downloaded artifact directory. The CLI requires Homebrew libffi on Apple
Silicon (`brew install libffi`). The binary is not notarized.

Pushing a stable version tag such as `v1.2.3` runs the same checks and
creates a draft GitHub Release with the verified archives. Review the
generated notes and attachments before publishing the draft manually.

## Source documentation

Install the documentation tools once in the local switch. The following
commands work from the project root.

```fish
opam install . --switch=. --deps-only --with-doc --with-test
make doc
make doc-open
```

`make doc` builds the public and private odoc pages and writes a local
index at `_build/midipatch.html`. Use `make doc-open` on its own to
rebuild and open that index with the macOS default browser.

Read the [architecture guide](architecture.md) for Mermaid diagrams,
source excerpts, failure scenarios and measurement boundaries. The shorter
[odoc chapter](architecture.mld) is available at the top of the local
HTML reference.

Start with `Patch_domain.Plan` for graph validation, `Midipatch.Router`
for connection ownership and `Core_midi.Relay` for packet forwarding.
Each module has an API page and links to the annotated source files.
The CLI and test pages use private documentation libraries built from
the same sources. Generating them does not start the router or run tests.
The complete offline site lives in `_build/reference/`.

## Develop in VS Code

Install the [OCaml Platform extension](https://ocaml.org/docs/set-up-editor)
and open the `midipatch` directory as your workspace. With opam 2.2 or
later, install the editor tools in the local switch.

```fish
opam install . --switch=. --deps-only --with-test --with-dev-setup
make watch
```

If prompted to choose a sandbox, select this project's local opam switch.
OCaml LSP provides diagnostics and navigation. OCamlFormat uses the version
and style in `.ocamlformat`. Keep the watch build running while editing.

## Translations

Edit `domain/messages.tsv` (key, English, Russian, separated by tabs).
Dune runs [ocsigen-i18n](https://github.com/ocsigen/ocsigen-i18n) to
generate the typed message functions. The translations ship inside the
binary. Use the same named placeholders in both languages and keep port
names, CLI flags and diagnostic event identifiers stable.

```fish
env MIDIPATCH_LANG=en make test
env MIDIPATCH_LANG=ru make test
```

## Project layout

- `domain/` contains `patch_domain`. It parses configuration, validates the
  graph, resolves ports and compares plans without system bindings or Eio.
- `lib/router.ml` reads port availability through a snapshot query.
  It validates the transition and computes the changes before issuing
  connect or disconnect commands. A failed query preserves active routes.
  The command handler manages rollback, retries and shutdown.
- `core_midi/` contains bindings, client lifetime management and virtual
  probes. Only MIDI commands load macOS frameworks.
- `bin/` combines Cmdliner, process signals, I/O and measurements.
- `test/` runs Alcotest with simulated connection operations.
