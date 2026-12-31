# Quick Start

Connect one MIDI controller to one synth on macOS. You will need a
controller that sends notes and a synth listening on the same MIDI
channel. Connect both devices and open Terminal.

Choose **one** setup method. If you have the prebuilt CLI, go straight to
[Use an archive](#use-an-archive).

## Build from source

Use a fish shell with Git, Make and opam installed. From a fresh checkout,
run these commands once. The first build also compiles OCaml dependencies.

```fish
git clone https://github.com/argent-smith/midipatch.git
cd midipatch
opam switch create . ocaml-base-compiler.5.5.2 --no-install --no-switch
opam install . --switch=. --deps-only --with-test
make build
```

Stay in the project directory and [find your ports](#1-find-your-ports).

## Use an archive

Choose the archive for your Mac. The release matrix targets macOS 26.
Use a native terminal and check the architecture with `uname -m`.

| Mac | Archive |
| --- | --- |
| Apple Silicon | `midipatch-macos-arm64.tar.gz` |
| Intel | `midipatch-macos-x86_64.tar.gz` |

The binary requires Homebrew libffi and is not notarized.
If macOS blocks it,
use the source build above.

```fish
brew install libffi
set package midipatch-macos-(uname -m)
tar -xzf "$package.tar.gz"
cd "$package"
```

## 1. Find your ports

Run `make devices` from source or `./midipatch devices` from the archive.
Look for a pair like this.

```text
IN   Launchpad Pro MK3 LPProMK3 MIDI
OUT  Arturia MicroFreak
```

`IN` sends messages into midipatch. `OUT` receives them from midipatch.

## 2. Create one route

**Source checkout** — run `nano config/routes.json` in the project root.
Make uses this local file for development.

**Archive** — create the user directory and open the CLI configuration.

```fish
mkdir -p ~/.config/midipatch
nano ~/.config/midipatch/routes.json
```

If you already have a plan, keep it and use the
[custom file options](routing.md) for this example. For a new file,
paste the JSON below. Replace both device names with names from your
list, including spaces but leaving out the `IN` and `OUT` prefixes.

```json
{
  "devices": {
    "keys": "Launchpad Pro MK3 LPProMK3 MIDI",
    "synth": "Arturia MicroFreak"
  },
  "routes": [
    { "from": "keys", "to": ["synth"] }
  ]
}
```

## 3. Check, then play

In nano, save with Ctrl+O, Enter and exit with Ctrl+X.
Run the first two commands in your column. Neither sends MIDI.

| Step | Source | Archive |
| --- | --- | --- |
| Validate | `make check` | `./midipatch check` |
| Inspect | `make routes` | `./midipatch routes` |
| Start | `make run` | `./midipatch start` |

Expect `Routes: 1` and `[available]`, or `Маршрутов: 1` and `[доступен]`
in [Russian](../README.md#choose-a-language).
If a port is missing, check its cable and copy its name again.

Disable duplicate forwarding in your DAW or other MIDI router. Run **Start**
once. Look for `LIVE 1/1` or `ЭФИР 1/1` and play a note. The `NT` indicator
should flash.
If it flashes but you hear nothing, check the synth's receive channel
and audio output. midipatch routes MIDI only.

Release the keys and press **q** to quit. Your file is ready for the next
session. See the [routing guide](routing.md) to add more destinations.
