# Routing and dashboard reference

[Project overview](../README.md) · [Quick Start](quick-start.md)

Run the Make targets below from the source checkout. If you have the
standalone executable, use the equivalent commands in the table.
Replace `FILE` with the path to your JSON file.

| Task | Source checkout | Standalone executable |
| --- | --- | --- |
| List ports | `make devices` | `./midipatch devices` |
| Validate | `make check CONFIG=FILE` | `./midipatch check -c FILE` |
| Inspect | `make routes CONFIG=FILE` | `./midipatch routes -c FILE` |
| Connect | `make run CONFIG=FILE` | `./midipatch start -c FILE` |
| Help | `make help` | `./midipatch --help` |

## Configure and run

Make uses the ignored `config/routes.json` in the checkout. The direct CLI
(including `dune exec midipatch --`) uses `~/.config/midipatch/routes.json`.
Neither falls back to the other file. Reloading reads the same path again.

For development, start from the example if needed.

```fish
make devices
test -e config/routes.json; or cp config/routes.example.json config/routes.json
```

To use a tested plan with the standalone CLI, copy it once. The following
commands preserve any existing user file.

```fish
mkdir -p ~/.config/midipatch
cp -n config/routes.json ~/.config/midipatch/routes.json
```

Edit your chosen file to match the port names reported by `devices`.
IN and OUT refer to the application's perspective.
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
The router takes an initial port snapshot and subscribes to CoreMIDI
notifications. The interactive dashboard uses a dedicated observer.
The polling fallback pumps the client run loop every 100 ms. Both
coalesce pending changes and skip enumeration on healthy idle ticks.
A manual reload also refreshes the snapshot.
After a failed refresh, the router retries on the next change or after
about a second. If startup fails, it closes connections already created.

Send SIGHUP to reload the file. Invalid configuration or ambiguous ports
leave the previous plan in effect. The router opens new connections before
removing obsolete ones. If setup fails, it attempts to roll back only the
new connections. If a disconnect fails, cleanup continues and the router
retries that connection on the next pass or at shutdown.

The router rejects changes that would create even a temporary feedback
loop. To reverse a route in that situation, stop the router and restart it
with the new configuration.

## Live dashboard

In an interactive terminal, `make run` opens a Notty dashboard.
The default mode (`TUI / 4D`) gives routing and terminal I/O separate
managed domains. The router samples activity every 100 ms. A blocked
terminal can delay keyboard input and final shutdown. The router keeps
processing topology events and signals while the display is blocked.
Ctypes registers incoming MIDI threads on the main domain. They forward
packets using an atomic snapshot of the routing table. The dashboard
reads activity counters without blocking the forwarding thread on I/O.

The [dedicated notification domain](https://github.com/argent-smith/midipatch/blob/main/docs/architecture.md#native-run-loop)
is enabled by default for the multi-domain dashboard. Use
`make run RUNLOOP=0` or `midipatch start --no-runloop` for `TUI / 3D`.
Plain, redirected, single-domain and system Thru modes keep polling by
default. Set `RUNLOOP=1` or pass `--runloop` to force the observer.

Use `make run SINGLE_DOMAIN=1` or `midipatch start --single-domain` to
compare against the shared-domain dashboard (`TUI / 1D`).
The header shows the mode alongside the connection count.
These modes share a process and do not pin threads to CPU cores.

Use `make run PLAIN=1` or `midipatch start --plain` for text logs without
MIDI monitoring. Redirecting stdin or stdout also selects plain mode.

Press a number to switch views without restarting the router.

| Key | View | Navigation |
| --- | --- | --- |
| `1` | Routing (default) | Tab toggles tree and matrix, arrows navigate |
| `2` | Pattern | Left/right scrolls lanes, up/down moves through time |
| `3` | Timeline | Same arrows, `+` and `-` zoom (1, 2 or 4 steps) |
| `4` | Full console | Up/down scrolls the log |

Space holds the display. Routing and live history continue. Press Space
again to return to live data. The two tracker views share 1024 steps and
keep the same end position when switching between them.

The first ticking input in route order drives the grid. Six MIDI Clock
pulses make one sixteenth note. BPM uses 24 intervals. Without Clock,
`FREE` advances on batches of events. Row numbers wrap from `3FF` to `000`.

Each input/channel pair gets a column in Pattern and a row in Timeline.
Pattern shows the last note and velocity, raw program, controller and
value per step in decimal (`C-4` is MIDI 60, `OFF` means release).
Timeline shows the latest populated step per group. It prefers a program
(`P1C` means PC 28), then a note, then a controller value (`C7F` means
127). This summary cannot display every note of a chord. The overload
indicator marks a truncated sample above 256 tracker events per input.

Both routing views use spare rows below the routes for recent log entries.
The log hides when space is tight. Press `4` for the scrollable history.

The routing tree groups destinations by input. Up/down changes groups
or pages. Cyan lines indicate recent input traffic, including Clock.
Matching input and output names group a device visually without implying
internal forwarding. Tab switches to the matrix. Left/right scrolls inputs
and up/down scrolls outputs.

In the matrix, each column represents one source and each row
one destination. Green dots mark connected routes. Amber circles identify
missing ports. A small dot means no route is configured for that pair.
Each column shows its source activity once, regardless of fan-out.
The meters show input traffic and cannot confirm delivery to a device.

- `NT` shows Note On and Note Off, `CC` control changes, `PC` program changes,
  `CK` MIDI Clock and `+` other messages.
- The graph in columns at least 32 cells wide covers ten 100 ms samples. It excludes
  Clock so that a steady pulse leaves musical events visible.
- The console shows route changes, errors, transport and raw program
  numbers (0–127) with channels (1–16). Each sample retains the latest
  16 program and transport events per source.

Use `r` to reload, `c` to clear the console
and `q` to stop. Type `:help` and press Enter to list console commands.
Escape cancels input. The minimum dashboard size is 56 × 9.

## Routing

In the [example configuration](../config/routes.example.json), `devices` maps
aliases to exact CoreMIDI names. Each entry in `routes` has one source
(`from`) and a list of destinations (`to`). Use `-c` to override the default
CLI path, `~/.config/midipatch/routes.json`. Relative overrides resolve from the
working directory.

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
exclude USB, audio and physical instruments.
The callback benchmark uses the same relay as `start` with metering enabled.

Both interactive and plain modes use the callback relay. This avoids
the system Thru path where MIDIServer crashes were observed with USB
traffic. The specific trigger remains unknown. For comparison only,
`midipatch start --system-thru` selects legacy Thru with plain logs.
Avoid this option on affected systems.

## Live Clock stress test

Run `make stress` alongside the existing router to compare controller and
hub timestamps. The default is passive. `make stress SEND=1` sends real
CC 119 on channel 16. Check the target and downstream MIDI settings first.

See the [stress test guide and measured results][stress-guide] for the
120 and 180 BPM runs, CLI options and timing definitions.

[stress-guide]: https://github.com/argent-smith/midipatch/blob/main/docs/stress.md
