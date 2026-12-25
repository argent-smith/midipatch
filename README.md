# midipatch

A CoreMIDI router for macOS. OCaml creates temporary Thru connections and
macOS forwards the MIDI messages. The project uses no custom C stubs.

## Build and test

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

## Configure and run

```fish
make devices
test -e config/routes.json; or cp config/routes.example.json config/routes.json
```

Edit the ignored file `config/routes.json` to match the exact port names
reported by `devices`. IN and OUT refer to the application's perspective.
An IN port supplies messages and an OUT port receives them.

```fish
make check
make routes
```

`check` validates the file offline. `routes` checks port availability
without creating connections. Disable duplicate routes in MIDI Rooms and
your DAW before starting. Run only one instance for a given routing plan.

```fish
make run
```

To use another file, pass `CONFIG` to `make check`, `make routes` or
`make run`. For example, `make check CONFIG=config/routes.example.json`
validates the example without touching your local configuration.

The router runs in the foreground. Ctrl+C or SIGTERM closes connections.
The router checks ports every second. Routes with missing ports wait until
those ports appear. If startup fails, the router closes connections it has
already created.

Send SIGHUP to reload the file. Invalid configuration or ambiguous ports
leave the previous plan in effect. The router opens new connections before
removing obsolete ones. If setup fails, it attempts to roll back only the
new connections. If a disconnect fails, cleanup continues and the router
retries that connection on the next pass or at shutdown.

The router rejects changes that would create even a temporary feedback
loop. To reverse a route in that situation, stop the router and restart it
with the new configuration.

## Live dashboard

In an interactive terminal, `make run` opens a Lambda-Term dashboard.
Use `make run PLAIN=1` or `midipatch start --plain` for text logs without
MIDI monitoring. Redirecting stdin or stdout also selects plain mode.

Each row represents one route. Green marks connected routes and amber
identifies missing ports. A passive CoreMIDI input monitors each distinct
source with a ready route. Rows sharing a source show the same activity.
The meters show input traffic and cannot confirm delivery to a device.

- `NT` shows Note On and Note Off, `CC` control changes, `PC` program changes,
  `CK` MIDI Clock and `+` other messages.
- The graph at 78 columns or wider covers ten 100 ms samples. It excludes
  Clock so that a steady pulse leaves musical events visible.
- The console shows route changes, errors, transport and raw program
  numbers (0–127) with channels (1–16). Each sample retains the latest
  16 program and transport events per source.

Use Up and Down to scroll routes, `r` to reload, `c` to clear the console
and `q` to stop. Type `:help` and press Enter to list console commands.
Escape cancels input. The minimum dashboard size is 56 × 9.

## Routing

In the [example configuration](config/routes.example.json), `devices` maps
aliases to exact CoreMIDI names. Each entry in `routes` has one source
(`from`) and a list of destinations (`to`). Use `-c` to override the default
path, `config/routes.json`, relative to the working directory.

Launchpad Pro MK3 MIDI feeds Midihub A. The return from Midihub A fans out
to MicroFreak, Hydrasynth, Tracker Mini, Ampero and Felucca. Each direction
uses a separate port. Midihub handles scene and channel selection.
This example has no direct USB route to Microcosm.

The router rejects ambiguous names, duplicate connections and cycles in
the named routes. It cannot detect feedback through other applications,
physical cables or internal device routing. Check names after swapping gear.

## Benchmark

Disable automatic forwarding from all sources in your DAW before running.

```fish
make benchmark
```

The benchmark compares system Thru with forwarding through an OCaml
callback on temporary virtual ports. After warm-up, each run sends 500
messages on channel 1 using CC 20–23. Each controller and value pair is
unique. Only the first matching response counts.

Latency runs from the call to `MIDIReceived` to entry into the receiver
callback. Results in microseconds include OCaml reception overhead and
exclude USB, audio and physical instruments. `start` always uses system Thru.

## Live Clock stress test

Run `make stress` alongside the existing router to compare controller and
hub timestamps. The default is passive. `make stress SEND=1` sends real
CC 119 on channel 16. Check the target and downstream MIDI settings first.

See the [stress test guide and measured results](docs/stress.md) for the
120 and 180 BPM runs, CLI options and timing definitions.

## Project layout

- `domain/` contains `patch_domain`. It parses configuration, validates the
  graph, resolves ports and compares plans without system bindings or Lwt.
- `lib/router.ml` reads port availability through a snapshot query.
  It validates the transition and computes the changes before issuing
  connect or disconnect commands. A failed query preserves active routes.
  The command handler manages rollback, retries and shutdown.
- `core_midi/` contains bindings, client lifetime management and virtual
  probes. Only MIDI commands load macOS frameworks.
- `bin/` combines Cmdliner, process signals, I/O and measurements.
- `test/` runs Alcotest with simulated connection operations.
