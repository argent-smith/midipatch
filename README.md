# midipatch

Route MIDI between controllers, synths and sequencers on macOS.
Save the wiring in a JSON file, start the router in Terminal and watch
notes, controller changes and MIDI Clock move through your setup.

**[Quick Start — play your first note](docs/quick-start.md)** ·
[Routing guide](docs/routing.md) ·
[Build from source](docs/development.md)

## What can I connect?

Start with a keyboard and a synth, or send one input to several outputs.
Any port visible to CoreMIDI can participate. No DAW or dedicated MIDI
hub is required.

```text
Controller ──▶ Midihub A ──┬──▶ MicroFreak
                           ├──▶ Hydrasynth
                           ├──▶ Tracker Mini
                           ├──▶ Ampero II Stomp
                           └──▶ Felucca
```

In this [example setup](config/routes.example.json), midipatch sends
the controller to the hub and distributes the hub's return to five
devices. The hub handles scenes and channel selection. **midipatch
forwards the original MIDI messages** to each configured destination.

## Get started

On macOS, follow the [Quick Start](docs/quick-start.md) to build the
CLI, identify your ports and check a route before sending MIDI.
If you already have the Apple Silicon archive, start with the
[standalone instructions][archive].

[archive]: https://github.com/argent-smith/midipatch/blob/main/docs/quick-start.md#use-an-archive

Already have a source checkout and a local switch? Try the included
example without opening any MIDI connections.

```fish
make check CONFIG=config/routes.example.json
```

Expect `Routes: 6` in English or `Маршрутов: 6` in Russian.

## Choose a language

The dashboard, command descriptions and reports support English and
Russian. Override the language for one session in fish.

```fish
env MIDIPATCH_LANG=ru make run
env MIDIPATCH_LANG=en ./midipatch start
```

The first nonempty value of `MIDIPATCH_LANG`, `LC_ALL`, `LC_MESSAGES` or
`LANG` wins. Russian locales such as `ru_RU.UTF-8` select Russian.
Other locales default to English. Command names, flags and MIDI port
names stay unchanged. Cmdliner headings, parser diagnostics and system
errors may appear in English.

## Watch a session

The dashboard opens in an interactive terminal. Press a number to
change views while the music keeps playing.

| Key | View | What to look for |
| --- | --- | --- |
| `1` | Routing | Follow the tree or press Tab for the connection matrix. |
| `2` | Pattern | Read notes, velocity, programs and controls by channel. |
| `3` | Timeline | Compare tracks over time. Zoom with `+` and `-`. |
| `4` | Console | Review port changes, transport events and errors. |

**Space** freezes the display while routing continues. Press **r** to
reload your file or **q** to close the routes and quit.

The tracker keeps 1,024 steps. With MIDI Clock, each step is a sixteenth
note. Without Clock, the grid advances as events arrive. The meters show
input activity. Check the receiving device to confirm delivery.

## Change your setup

| Launch method | Default configuration | Override |
| --- | --- | --- |
| Make in a checkout | `config/routes.json` | `CONFIG=FILE` |
| Direct CLI | `~/.config/midipatch/routes.json` | `-c FILE` |

The two plans are independent. See the
[configuration guide](docs/routing.md#configure-and-run) to copy a tested
checkout plan into your user directory.

- **Swap a device.** midipatch watches for port changes and reconnects
  matching ports when they return.
- **Edit a route.** Save the JSON and press `r`. If validation fails,
  the previous plan stays active. Check page `4` for the error.
- **Run without the dashboard.** Use `make run PLAIN=1` from the source
  tree or `./midipatch start --plain` with the CLI.

## Learn more

- [Routing and dashboard reference](docs/routing.md) covers configuration,
  keyboard shortcuts, Clock and feedback prevention.
- [Development guide](docs/development.md) covers builds, tests, VS Code,
  API documentation and releases.
- [Architecture](docs/architecture.md) explains CoreMIDI, Eio and the
  routing lifecycle.
- [Dashboard architecture](docs/dashboard.md) follows keyboard and MIDI
  events from the controller to the incremental terminal renderer.
- [Timing measurements](docs/stress.md) describes the test setup and
  recorded latency and jitter.

For a bug report, [open an issue](https://github.com/argent-smith/midipatch/issues)
with your macOS version, the command you ran and a minimal routing example.

## License

[BSD 3-Clause](LICENSE). Dependencies retain their own licenses.
