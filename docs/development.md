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
checks Markdown, workflows and shell scripts on Linux independently of
macOS capacity. The macOS 26 job checks the ARM64 binary, OCaml 5.5.2
build, formatting, opam metadata, tests in both languages and offline
documentation. It starts the router with a temporary virtual pair only.
Run `bash ci/virtual.sh` to reproduce the delivery, reconnect, burst,
cancellation and polling checks. Timeouts bound hangs. Timing samples
are diagnostic. Inspect the virtual-midi-log artifact on failure.

If no Mac acquires the job before checkout, retry the failed job once.
If capacity is still unavailable, defer the build until a hosted Apple
Silicon runner is available. Keep the Linux result and block release.
Never substitute an Intel archive. For a baseline, run the workflow
manually with cold_cache enabled, then with it disabled. Record both
run links and artifact IDs and check for a cache hit in the setup log.
A cache miss requires another warm run. The
[previous ARM build](https://github.com/argent-smith/midipatch/actions/runs/52408046281)
predates these checks.

Each successful build keeps the CLI archive, offline documentation and
SHA-256 checksums for 14 days. Run `shasum -a 256 -c SHA256SUMS` in the
downloaded artifact directory. The CLI requires Homebrew libffi on Apple
Silicon (`brew install libffi`). The binary is not notarized.

Pushing a stable version tag such as `v1.2.3` runs the same checks and
creates a draft GitHub Release with the verified archives. Review the
generated notes and attachments before publishing the draft manually.

Both jobs must pass before a draft can be created. Manual runs instead
rehearse the same release script with a local tag and simulated GitHub
CLI. Run `bash ci/package.sh` after building the CLI and docs, then
`bash ci/rehearse.sh`. Only the real tag job checks GitHub-generated
notes and downloads the actual draft assets for byte comparison.

If checks fail before creation, fix the failure and retry only after
confirming no draft exists. If upload or verification fails, inspect the
existing draft and compare all three assets with the original build.
Keep it unpublished. Repair missing files on that draft and recheck
the notes, commit and bytes. Never move a tag or overwrite a published
release. Use a new version for code changes.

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
