# midipatch for Apple Silicon

Start with the [Quick Start](docs/quick-start.md#use-an-archive).
Read the [routing guide](docs/routing.md) for MIDI port names and controls.

Check the [example](config/routes.example.json) without opening MIDI ports.

```fish
./midipatch check -c routes.example.json
```

## Choose a language

Set `MIDIPATCH_LANG` to `en` or `ru` for one command.

```fish
env MIDIPATCH_LANG=ru ./midipatch --help
```
