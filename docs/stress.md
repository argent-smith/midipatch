# MIDI Clock stress test

## What the command measures

Run `midipatch stress` alongside an existing route. It opens input ports
on the controller and hub return. It never creates a Thru connection,
changes the preset or generates notes, Clock, transport or scene commands.

The configuration must have one edge whose source is never a destination.
That edge identifies the controller and the hub. Its destination name must
also identify the hub's return source. Check the names with `make devices`.
Use a separate two-device config for the monitor if the routing graph has
several inputs. Pass it as `CONFIG=path` or `-c path`.

## Run a test

1. Start the router once. Keep Clock running at a constant tempo. Disable
   duplicate routes and automatic forwarding from all inputs in the DAW.
2. Run `make stress` in a second terminal for a passive check. The command
   prints both endpoint names. Confirm the intended hub before sending.
3. Before enabling output, check that every downstream device ignores
   CC 119 on channel 16, including Omni and MIDI Learn settings. Disable
   other senders of that CC. The hub can forward it to every destination.
4. For the measured setup, use either command below. Wait for the baseline
   to finish, alternate scenes 1 and 2 about twice a second for 20 seconds,
   then let Clock run until the command exits. Repeat at the next tempo.

```fish
make stress SEND=1 BASELINE=12 DURATION=60 RATE=500 RESPONSE_CHANNEL=8
dune exec midipatch -- stress --send --response-channel 8
```

| CLI | Make | Default | Meaning |
| --- | --- | --- | --- |
| `--config` | `CONFIG` | `config/routes.json` | Port names and routes |
| `--baseline` | `BASELINE` | 12 | Passive seconds, 1–60 |
| `--duration` | `DURATION` | 60 | Measurement seconds, 1–300 |
| `--rate` | `RATE` | 500 | Target CC/s, 1–1000 |
| `--send` | `SEND=1` | Off | Enable CC output to the hub |
| `--response-channel` | `RESPONSE_CHANNEL` | Off | PC reply channel, 1–16 |

The generator cycles through values 0–127. The achieved rate depends on
scheduling. The command checks the number and order of returned values.
The optional PC check expects exactly one response on the selected channel
per input PC on channel 16, in order. It measures latency, without assuming
a particular bank or program mapping. Omit this option for Clock-only runs.

## Reading the report

CoreMIDI packet timestamps use the Mac host clock. For each pulse, latency
is the hub return time minus the controller input time. Added jitter is
the absolute change in latency between consecutive pulses, equivalently
the absolute difference between the two corresponding Clock intervals.
Tempo assumes 24 pulses per quarter note. All timing values are in ms.

The command reports the baseline and full measurement. With at least two
channel 16 program changes it also reports the window from 100 ms before
the first to 200 ms after the last, clipped to the measurement. If at least
three seconds remain, it reports a tail starting 500 ms after the last PC
and ending 100 ms before the end. CC continues throughout an active test.

Keep the clock source running. The monitor requires timestamped events,
at least two input pulses per window, strictly increasing Clock timestamps,
equal counts and nonnegative delays below half the mean input period.
It rejects ambiguous pairings. Counts refer to pulses observed at the two
ports. They cannot detect a pause common to both streams. The monitor
allows 150 ms for trailing replies and buffers up to 500,000 relevant
events per port. A failed baseline prevents CC transmission.

## Recorded measurements

The original hardware runs used a standalone OCaml sender and a passive
CoreMIDI recorder. The integrated analyzer reproduced the full-minute
and scene-window results below from the original packet timestamps.
The measurement path was Launchpad Pro MK3 MIDI through macOS CoreMIDI
Thru to Midihub USB A and back to the Mac. All five fan-out routes were
enabled. These times exclude delivery from the Mac to the instruments,
patch loading and audio latency.

| Setting | 120 BPM | 180 BPM |
| --- | ---: | ---: |
| Observed BPM over 60 s | 120.300 | 180.450 |
| CC sent and returned | 29,414 | 29,741 |
| Achieved CC/s | 490.2 | 495.7 |
| Clock in and out | 2,887 | 4,331 |
| Scene requests and replies on channel 8 | 40 | 40 |
| PC reply latency p95 (ms) | 1.4344 | 1.3045 |

Clock latency and added jitter in milliseconds follow. Each row has
matching input and return counts. The baseline was 12 seconds at each
tempo. The scene windows lasted 21.39 and 21.11 seconds respectively.

| BPM | Window | Pulses | p50 | p95 | p99 | Max | Jitter p95 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 | Baseline | 578 | 0.6550 | 0.7606 | 0.9804 | 1.3229 | 0.1429 |
| 120 | Full minute | 2887 | 0.6353 | 0.7912 | 0.9444 | 2.4293 | 0.2932 |
| 120 | CC + scenes | 1030 | 0.6383 | 0.7950 | 0.9151 | 1.4493 | 0.2885 |
| 120 | CC tail | 1179 | 0.6287 | 0.7901 | 0.9600 | 2.4293 | 0.3042 |
| 180 | Baseline | 866 | 0.6454 | 0.7387 | 0.7991 | 2.2000 | 0.1253 |
| 180 | Full minute | 4331 | 0.6350 | 0.7926 | 0.9110 | 4.1045 | 0.2626 |
| 180 | CC + scenes | 1524 | 0.6319 | 0.7751 | 0.9638 | 4.1045 | 0.2581 |
| 180 | CC tail | 2104 | 0.6392 | 0.7949 | 0.8818 | 0.9831 | 0.2556 |

Both runs preserved the CC sequence. The original, preset-specific check
also matched all 80 bank and program sequences byte for byte. Added jitter
at p95 roughly doubled under CC traffic. The largest Clock delay occurred
at 180 BPM, 72 ms from the nearest scene request. These two runs do not
establish its cause or a worst-case bound.
