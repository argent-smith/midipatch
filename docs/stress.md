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
dune exec midipatch -- stress -c config/routes.json --send --response-channel 8
```

Make uses `config/routes.json`. The CLI uses `~/.config/midipatch/routes.json`
unless you pass `-c`. Use the same plan for routing and measurement.

| CLI | Make | Default | Meaning |
| --- | --- | --- | --- |
| `--config` | `CONFIG` | See above | Routes |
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

## Runtime diagnostics

In one terminal run `make run RUNLOOP=1 DIAG=1`. The start flag
`--diagnostics` enables OCaml runtime events. Use the router PID shown
at startup or the numeric prefix of its live `.events` file. In another
terminal in the same project directory, run `make stress TRACE_PID=12345`
with that PID. The CLI equivalent is `midipatch stress --trace-pid 12345`.
Keep the router alive throughout. Both processes must use the same
`OCAML_RUNTIME_EVENTS_DIR` if set. Tracing is optional and adds overhead.

The external monitor drains the router rings every 100 ms. It aligns
runtime timestamps with the midpoint of two runtime clock reads around
a Mach clock sample. It reports selected minor, major and stop-the-world
(STW) intervals per ring. Nested and concurrent intervals overlap.
Do not sum them. Trace loss is cumulative since initial synchronization.
Only completed spans can be matched.

A diagnostic fiber requests a 10 ms sleep on the routing domain.
Lateness includes timer granularity, OS scheduling and Eio dispatch.
It does not measure the native MIDI thread's scheduling delay. For the
five largest absolute Clock delays per window, the report lists spans
intersecting the input-to-return interval. Durations describe whole
spans in milliseconds. Timestamps are relative to the monitor origin.
Coincidence cannot establish causation.

Equal, ordered streams retain positional latency and jitter when a
delay is negative or reaches half a period. The entire distribution
is provisional. The command still fails and a rejected baseline still
prevents transmission. Missing or unordered samples cannot support a
positional report. The virtual probe's `--clocks` mode prints a temporary
plan and emits two independent streams with deliberate outliers. This
tests the analyzer without measuring actual relay performance.

### Three-domain dashboard with tracing

Passive runs at 180.45 BPM with the dedicated run loop, no scene
requests and no injected CC. Each row excludes its 12-second baseline.
All times are in milliseconds. No trace loss was reported.

| Run | Pairs | p50 | p95 | p99 | Max | Jitter p95 | Wake lag p99 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 4331 | 0.6963 | 0.7879 | 0.8465 | 2.2301 | 0.1273 | 5.3083 |
| 2 | 4330 | 0.7024 | 0.7902 | 0.8983 | 3.4176 | 0.1304 | 6.9415 |
| 3 | 4331 | 0.7072 | 0.7977 | 0.9165 | 3.1653 | 0.1308 | 6.0207 |

All 12,992 inputs matched. Five of the fifteen selected tails overlapped
GC or STW activity, including the first run's maximum. The second and
third maxima had no recorded overlap with either GC/STW or wake lag.
These selected samples do not establish an excess over chance. The
previous untraced 7.5432 ms outlier remains unexplained. The largest
baseline delay was 5.9253 ms and overlapped a late routing fiber wake.

### Terminal backpressure investigation

Two 120-second runs at 180.45 BPM used the same run-loop observer,
500 CC/s target, 40 scene requests and runtime tracing. Neither trace
reported loss. Both runs had one ambiguous Clock pair and failed strict
validation. Return counts matched and every test CC returned in order.

| Mode | Clock | CC/s | Wake p99 (ms) | Wake max (ms) | Clock max (ms)* |
| --- | ---: | ---: | ---: | ---: | ---: |
| TUI / 3D | 8662 | 487.6 | 8.1905 | 2031.8328 | 9.4955 |
| Plain | 8661 | 482.2 | 5.0050 | 15.6222 | 13.1490 |

\* Positional estimates only. Both Clock peaks overlapped STW. Plain
mode also changes domain placement and disables monitoring. The runs
alone cannot identify why the dashboard stalled.

With diagnostics enabled, `midipatch.prepare` times image construction.
`midipatch.present` covers Notty encoding, synchronous output and flush.
The monitor counts late wakes of at least 100 ms overlapping each stage.
Only completed calls are visible.

A temporary OCaml harness started a separate dashboard on an 80-row,
240-column PTY. It sent 50 clear keys 40 ms apart. After startup the
reader either drained continuously or paused for two seconds during
redraws. Independent virtual Clock streams supplied timestamps only.

| PTY reader | Prepare max (ms) | Present max (ms) | Wake max (ms) |
| --- | ---: | ---: | ---: |
| Continuous | 0.2337 | 1.3932 | 6.8693 |
| Paused | 0.1569 | 2010.6984 | 2001.0333 |

The sole wake over 100 ms overlapped presentation. No selected GC/STW
phases were observed in that window. This reproduces a blocking path.
The earlier hardware trace lacked frame markers, so the specific cause
of its two-second delay remains unconfirmed.

### Isolated terminal domain

The same virtual fixture ran after moving terminal I/O to its own
managed domain. The heartbeat stayed on the routing domain. These
three-second windows exclude the initial one-second baseline.

| Reader | Present max (ms) | Wake p99 (ms) | Wake max (ms) | Wakes ≥100 ms |
| --- | ---: | ---: | ---: | ---: |
| Continuous | 0.6923 | 3.6295 | 4.8873 | 0 |
| Paused for 2 s | 2004.5873 | 3.7280 | 7.3984 | 0 |
| Paused with SIGHUP | 2004.8046 | 6.3796 | 7.7852 | 0 |

For the reload check, the router opened a temporary FIFO at its config
path. A waiting writer supplied the original plan before the terminal
resumed. Starting the writer only after the signal produced a separate
283.85 ms delay. A synchronous config read still blocks the router.

The fixture emits deliberately ambiguous Clock pairs. It tests control
responsiveness and cannot measure MIDI relay latency. Terminal keys and
shutdown can still wait for a synchronous terminal write to finish.

### Four-domain hardware load test

The isolated dashboard ran alongside the routing domain, MIDI callback
domain and native observer. The monitor measured Launchpad Pro MK3 input
to Midihub USB A return with five downstream routes active. The editor
reported no MIDI mappings. Oracle passed all 128 values of CC 119 on
channel 16 unchanged to USB A. Receiver settings were confirmed separately.

Start the router with `make run RUNLOOP=1 DIAG=1`. After checking that
the receivers ignore the test CC, substitute the actual router PID
for 12345 in the second terminal.

```fish
make stress TRACE_PID=12345 BASELINE=12 DURATION=120 RATE=500 \
  SEND=1 RESPONSE_CHANNEL=8
```

At 180.45 BPM, all 8,662 Clock pulses passed strict matching. All
57,778 CC messages returned in order (481.5 CC/s). The monitor paired
40 channel 16 scene requests with 40 channel 8 responses by position.
The PC timings exclude patch loading and audio latency.

Latency and added jitter are in milliseconds. The baseline precedes the
120-second load. Scene and tail windows are subsets of the loaded run.

| Window | Pairs | p50 | p95 | p99 | Max | Jitter p95 | Jitter p99 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Baseline | 866 | 0.6943 | 0.7832 | 0.8628 | 1.7835 | 0.1134 | 0.2300 |
| Full load | 8662 | 0.6347 | 0.7644 | 0.9300 | 5.3541 | 0.2878 | 0.7186 |
| During scenes | 1873 | 0.6329 | 0.7619 | 0.8745 | 5.3541 | 0.2689 | 0.5536 |
| After scenes | 6102 | 0.6349 | 0.7631 | 0.9319 | 4.6255 | 0.2926 | 0.6930 |
| PC response | 40 | 1.1110 | 1.4963 | 1.6965 | 1.6965 | — | — |

The trace recorded 10,853 routing fiber wakes without event loss.
Wake lateness was 2.5009 ms at p95, 5.2730 ms at p99 and 13.7577 ms
at maximum. No wake was 100 ms late. Across 1,117 frames, preparation
peaked at 4.9870 ms and presentation at 30.2555 ms.

Clock pulse 1,254 overlapped STW activity on all four domains and a
terminal write. The longest STW handler spanned 6.1643 ms. Concurrent
intervals alone cannot identify the cause. This single run did not
reproduce the two-second terminal stall used in the PTY experiment.

## Eio relay on hardware

On 27 December 2026 the two-domain dashboard ran with CoreMIDI
notifications. The monitor compared Launchpad Pro MK3 input timestamps
with the return from Midihub USB A. All five downstream routes were
enabled. No measurement here includes instrument or audio latency.

### Passive Clock runs

Each row covers 60 seconds after a two-second baseline. The table shows
three consecutive steady runs per tempo. A further minute at 120.30 BPM
and a transition minute averaging 127.61 BPM were excluded from the
180 BPM series. All numbers after Clock are milliseconds.

| BPM | Clock pairs | p50 | p95 | p99 | Max | Jitter p95 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 120.30 | 2888 | 0.7129 | 0.7832 | 0.8277 | 4.0365 | 0.1003 |
| 120.30 | 2887 | 0.7170 | 0.7981 | 0.8605 | 4.3469 | 0.1124 |
| 120.30 | 2887 | 0.7254 | 0.8157 | 0.8885 | 6.3537 | 0.1305 |
| 180.45 | 4331 | 0.7308 | 0.8250 | 0.9252 | 2.5030 | 0.1364 |
| 180.45 | 4331 | 0.7175 | 0.7955 | 0.8729 | 4.8460 | 0.1107 |
| 180.45 | 4331 | 0.7222 | 0.8204 | 0.9427 | 3.6116 | 0.1355 |

Every input pulse had a matching return in all six windows. At 180 BPM
the earlier event-driven build accepted two of three minutes. The small
sample and differences between runs limit conclusions about scheduling.

### CC load and scene changes

The editor reported no mappings. Oracle passed all 128 values of CC 119
on channel 16 unchanged. Receiver settings were confirmed separately.
The first two 60-second attempts captured one and zero requests. The
second failed the requested PC response check. Both returned every Clock
and CC message. Extending the window gave the operator time to alternate
the two scenes 40 times. The recorded command sends real MIDI traffic.

```fish
make stress SEND=1 BASELINE=12 DURATION=120 RATE=500 RESPONSE_CHANNEL=8
```

At 180.45 BPM all 8,662 Clock pulses and 59,473 CC messages returned in
order (495.6 CC/s). The monitor paired 40 requests on channel 16 with
40 replies on channel 8 by position. It did not verify program numbers.

Latency and added Clock jitter in milliseconds. Scene and tail windows
are subsets of the loaded interval. The earlier test lasted 60 seconds.

| Window | Pairs | p50 | p95 | p99 | Max | Jitter p95 | Jitter p99 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Baseline | 867 | 0.7334 | 0.8416 | 1.0503 | 2.6765 | 0.1496 | 0.5468 |
| Full run | 8662 | 0.6628 | 0.8295 | 0.9418 | 3.6386 | 0.3136 | 0.5255 |
| During scenes | 2101 | 0.6579 | 0.8151 | 0.9418 | 3.3191 | 0.3183 | 0.6134 |
| After scenes | 5373 | 0.6677 | 0.8385 | 0.9397 | 3.6386 | 0.3129 | 0.4847 |
| PC response | 40 | 1.1642 | 1.6307 | 2.7247 | 2.7247 | — | — |

Clock p99 differed by 0.0021 ms between the scene and tail windows.
Both windows included CC traffic. The higher p95 jitter under load
relative to the brief baseline merits repeat runs before attributing
the difference to one mechanism.

## Callback relay before Eio

On 26 December 2026 the Launchpad Pro MK3 sent Clock to Midihub USB A
through the OCaml relay. The monitor measured the return to the Mac with
all five downstream routes enabled. These numbers exclude instrument
response, patch loading and audio latency.

### Load test at 180 BPM

The two-domain dashboard and CoreMIDI notifications were enabled. The
60-second run at 180.45 BPM returned **4,331 of 4,331 Clock pulses**.
All **29,171 CC messages** came back in order at 486.2 CC/s against a
target of 500 CC/s. All **40 scene requests** on channel 16 had a PC
response on channel 8. The test used this command.

```fish
make stress SEND=1 BASELINE=12 DURATION=60 RATE=500 RESPONSE_CHANNEL=8
```

The editor reported no MIDI mappings. In simulation the preset passed
all 128 values of CC 119 on channel 16 unchanged. Both scene commands
produced the same 22 output messages with and without the CC stream.
The editor preset and revision matched before and after the test.
The simulation does not establish how other receivers handle CC 119.

Latency in ms. The scene and tail windows are subsets of the full minute.

| Window | Count | p50 | p95 | p99 | Max |
| --- | ---: | ---: | ---: | ---: | ---: |
| Clock baseline, 12 s | 867 | 0.7290 | 1.1005 | 1.7689 | 4.6819 |
| Clock full minute | 4331 | 0.6567 | 0.8375 | 1.3534 | 4.8591 |
| Clock during scenes | 1708 | 0.6566 | 0.8430 | 1.2439 | 4.8591 |
| Clock after scenes | 360 | 0.6465 | 0.7940 | 1.3284 | 3.4196 |
| PC response | 40 | 1.1499 | 1.5222 | 1.6723 | 1.6723 |

Added Clock jitter in ms.

| Window | p50 | p95 | p99 | Max |
| --- | ---: | ---: | ---: | ---: |
| Baseline | 0.0517 | 0.6666 | 1.5626 | 3.9212 |
| Full minute | 0.0718 | 0.3515 | 1.2493 | 4.2645 |
| During scenes | 0.0673 | 0.3374 | 1.2723 | 4.2645 |
| After scenes | 0.0770 | 0.3762 | 1.4521 | 2.7445 |

Clock latency p95 during scene changes was close to the full-minute
value. One run cannot establish a worst-case bound or show that adding
load improves timing.

### Passive comparisons

Each row is one accepted 60-second run. Use
`make stress BASELINE=2 DURATION=60` with the router running separately.
Plain disables the dashboard. 1D shares a domain with the dashboard.
2D runs the dashboard in a separate domain. Polling refers to the earlier
one-second port scan. Events refers to the CoreMIDI notification build.

| Ports | Mode | BPM | Clock | p50 | p95 | p99 | Max | Jitter p95 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Poll | Plain | 60 | 1444 | 0.7074 | 0.7967 | 2.1004 | 9.8636 | 0.1679 |
| Poll | 1D | 60 | 1443 | 0.7386 | 1.5015 | 5.4265 | 8.4295 | 3.0678 |
| Poll | 2D | 60 | 1444 | 0.7175 | 1.1478 | 2.4660 | 6.7957 | 0.7064 |
| Poll | 2D | 120 | 2887 | 0.7273 | 1.2007 | 2.2981 | 9.9476 | 0.7717 |
| Poll | 2D | 180 | 4331 | 0.7095 | 1.0461 | 1.7550 | 6.7700 | 0.5006 |
| Events | 2D | 180 | 4331 | 0.7118 | 0.9250 | 1.2610 | 3.9482 | 0.3225 |
| Events | 2D | 180 | 4331 | 0.7172 | 0.9546 | 1.4173 | 4.9288 | 0.4998 |

The accepted rows understate outliers. At 180 BPM the matching limit
was about 6.927 ms. The following series include rejected minutes.
Values are the first ambiguous delay reported in each rejected window,
in ms. Equal return timestamps also invalidate a window.

| 180 BPM series | Accepted | Rejection details |
| --- | ---: | --- |
| Poll, 2D, initial | 0/3 | 6.9557, equal timestamps, 9.9513 |
| Poll, Plain | 0/3 | 6.9930, 8.3680, 9.5602 |
| Poll, 2D, reconnect fix | 1/3 | Equal timestamps, 9.3176 |
| Events, 2D | 2/3 | 12.3982 |

The operator stopped the router during one additional event-driven run
(4,331 input pulses and 2,715 returns). Its replacement completed after
restart. The table excludes that interrupted attempt. At 60 BPM a plain
run also failed the matching check at 23.0855 ms. A 1D run recorded
1,444 inputs and 1,402 returns around a process change. These samples
cannot establish whether a particular pulse was lost.

### Virtual diagnostics

A separate five-output test timed 5,000 packets at the fifth virtual
receiver. Each mode delivered 25,000 packets across all outputs.
The following numbers are in **microseconds** and exclude USB.

| Mode | p50 | p95 | p99 | Max |
| --- | ---: | ---: | ---: | ---: |
| Plain | 96.67 | 231.46 | 1621.46 | 9460.54 |
| 1D | 107.21 | 252.00 | 1527.33 | 5281.54 |
| 2D | 95.88 | 200.62 | 1065.75 | 5000.50 |

In a separate plain-mode trace, a 7.42 ms outlier fell outside the
tracked GC phases. With runtime tracing enabled, a one-second port scan
gave 1.43 ms p99 and 6.25 ms maximum latency. A ten-second scan gave
1.07 ms and 3.69 ms respectively. These short trials motivated testing
notifications. They do not isolate GC or port scanning as the cause of
the hardware outliers. No GC correction was subtracted.

With notifications enabled, the steady virtual route delivered all
24,000 packets while another source disconnected and returned three
times. In the 2D dashboard, five virtual destinations appeared and
disappeared together. All five received 5,000 packets each.

## Historical CoreMIDI Thru measurements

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
