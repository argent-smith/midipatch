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

## Release dependencies

CI installs the exact versions in `midipatch.opam.locked` on OCaml 5.5.2.
Run `bash ci/install-locked.sh` in a fresh checkout after creating the
local switch as shown above. This can change versions in an existing
switch. Ordinary development can still use the unlocked commands.

To update the lock, use a separate checkout with a fresh 5.5.2 switch.
Edit dependency constraints in `dune-project`, regenerate
`midipatch.opam` with Dune and run the following commands.

```fish
opam update
opam install . --deps-only --with-test --with-doc
opam install ocamlformat.0.30.0
bash ci/update-lock.sh
git diff -- midipatch.opam midipatch.opam.locked
```

Review compiler, formatter and transitive version changes, including
prereleases and pins. OCaml 5.5.2 requires a newer ocamlfind than 1.9.8,
so this lock uses 1.9.9~preview. The generator excludes the language
server and requires the formatter, Alcotest, odoc and ocsigen-i18n. The first
comment records the SHA-256 of the generated package definition.
Commit the lock with its source changes. The lock digest is part of
the setup-ocaml cache key.

Run the manual workflow with `cold_cache` enabled. Two independent
macOS jobs install with caching disabled and compare SHA-256 digests
of sorted installed package names and versions. Inspect the package
lists in the job logs on mismatch. The comparison covers opam packages,
including the compiler. It does not cover the SDK or system libraries.
The second job rebuilds the executable and saves it as `independent-cli`
for binary comparison. The version check does not require byte identity.

Manual runs and stable tags also build and test with OCaml 5.4.0
using the original constraints. A failure blocks the draft release.

## Continuous integration and releases

[GitHub Actions](https://github.com/argent-smith/midipatch/actions)
checks Markdown, workflows and shell scripts on Linux independently of
macOS capacity. Both macOS 26 jobs check a native binary, OCaml 5.5.2
build, formatting, opam metadata, tests in both languages and offline
documentation. It starts the router with a temporary virtual pair only.
Run `bash ci/virtual.sh` to reproduce the delivery, reconnect, burst,
cancellation and polling checks. Timeouts bound hangs. Timing samples
are diagnostic.
Inspect the matching virtual-midi-log artifact on failure.

If no Mac acquires the job before checkout, retry the failed job once.
If capacity is still unavailable, defer the build until a matching
runner is available. Keep the Linux result and block release.
Never relabel a binary. For a baseline, run the workflow
manually with cold_cache enabled, then with it disabled. Record both
run links and artifact IDs and check for a cache hit in the setup log.
A cache miss requires another warm run.

### Apple Silicon baseline

Both jobs built commit `80c8352` on 2026-12-29. Times exclude queueing.
The cold job disabled setup-ocaml caching. The warm job restored an
existing opam cache. The jobs ran concurrently.

| Run | macOS job | Artifact ID |
| --- | ---: | --- |
| [Cold][cold] | 9m 58s | 18188113456 |
| [Warm][warm] | 7m 38s | 18189362973 |

[cold]: https://github.com/argent-smith/midipatch/actions/runs/52623745173
[warm]: https://github.com/argent-smith/midipatch/actions/runs/52623733196

Both downloaded archive pairs passed their own SHA-256 checks.
The two 8,671,464-byte executables differed only in the Mach-O UUID,
189 object-file timestamps (`N_OSO`) and the code signature. All
file-backed sections matched. This comparison does not establish
reproducibility across two clean dependency resolutions.

### Release verification

Intel installs Homebrew libffi and checks its pkg-config entry.
It uses a checksummed opam 2.6.1 binary and a fresh local switch.
This avoids building Darcs and Mercurial from source during setup.
Only the Apple Silicon job uses the setup-ocaml cache.

The matrix targets macOS 26 on Apple Silicon (`arm64`) and Intel
(`x86_64`). Older versions are unverified. Each job checks the host
and Mach-O architecture, runs both locales, tests native packet
iteration against CoreMIDI and checks the extracted archives. The SDK
pads packets to four bytes on ARM64 and packs them tightly on Intel.

The `distribution` artifact contains both CLI archives, one offline
reference from the ARM64 job and a common SHA-256 manifest. It expires
after 14 days. Run `shasum -a 256 -c SHA256SUMS` in the extracted
directory. Both binaries require native Homebrew libffi
(`brew install libffi`) and are not notarized.

Pushing a stable version tag such as `v1.2.3` runs the same checks and
creates a draft GitHub Release with the verified archives. Review the
generated notes and attachments before publishing the draft manually.

Linux, both native builds, assembly and the minimum compiler check
must pass before drafting.
Manual runs rehearse the same release script with a local tag and simulated GitHub
CLI. It rejects a wrong commit, corrupt manifest, empty notes, a changed
archive with a matching replacement manifest and a duplicate draft.
Run `bash ci/package.sh` on each Mac after building the CLI and docs.
Collect both `parts/midipatch-*` directories under `parts/`, run
`bash ci/assemble.sh` and then `bash ci/rehearse.sh`.
Only the real tag job checks GitHub-generated
notes and downloads the actual draft assets for byte comparison.

If checks fail before creation, fix the failure and retry only after
confirming no draft exists. If upload or verification fails, inspect the
existing draft and compare all four assets with the original build.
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
