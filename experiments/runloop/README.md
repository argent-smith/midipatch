# CoreMIDI notifications without a polling timer

This macOS experiment replaces the 100 ms topology check with a blocking
Core Foundation run loop in its own OCaml domain. A single Eio consumer
waits for a signal and checks a fresh list of endpoint references.
The multi-domain dashboard uses this observer by default. Pass
`--no-runloop` to compare with the polling fallback.

## Reproduce

Run from the project root using the local switch. Each invocation must be
a fresh process. For a first check use one cycle, then omit `--cycles`
for the ten-cycle comparison.

```fish
opam exec --switch=. -- dune build experiments/runloop/probe.exe
set probe _build/default/experiments/runloop/probe.exe
$probe --cycles 1
$probe
$probe --poll
$probe --burst
$probe --cancel
```

The program creates and removes temporary virtual endpoints with the
prefix `MP-CF-`. They are visible system-wide, so other MIDI clients
can receive topology notifications. Use a quiet setup for timing runs.
The probe never connects a physical endpoint, opens a Thru route,
loads the local routing configuration or sends MIDI packets.
It does not require the main router to be running.

`--cycles N` accepts 1 through 100 cycles per direction. Each cycle
creates one endpoint and waits for its presence, then removes it and
waits for its absence. A missing transition fails after three seconds
of waiting. The timeout cannot interrupt a stuck native call. The test
runs below also used an external process timeout of 25 seconds for
ten cycles and five seconds for each cancellation test.

## Ownership and signaling

The installed macOS SDK's `MIDIServices.h` documents that the notification
procedure runs on the run loop current at the first `MIDIClientCreate`.
[Native](../../core_midi/native.ml) creates that client before the generator client.
It checks the current run-loop pointer on every relevant notification.
The probe shares the production [bindings](../../core_midi/bindings.ml)
through a Dune source copy. There are no additional C stubs.

```mermaid
sequenceDiagram
    participant E as Eio consumer
    participant O as Raw owner domain
    participant C as Core Foundation
    E->>O: Start with Domain_manager.run_raw
    O->>C: Create observer and install stop source
    O-->>E: Resolve readiness promise
    O->>C: CFRunLoopRun with runtime lock released
    E->>E: Create virtual port and await semaphore
    C-->>O: Notify on owner run loop
    O-->>E: Release only on first pending change
    E->>E: Clear pending timestamp and query endpoint IDs
    E->>C: Signal stop source and wake owner
    C-->>O: Perform stop on owner thread
    O->>O: Invalidate source and dispose observer
    O-->>E: Join before leaving switch
```

[Bridge](../../core_midi/bridge.ml) uses a thread-safe Eio semaphore and one atomic
optional timestamp. The timestamp records the first unconsumed change.
A compare-and-set from empty to occupied releases one token. Further
notifications coalesce until the consumer exchanges the cell for empty.
The consumer clears it before querying the current state so a change
during the query can trigger a later pass. One reader owns this protocol.
The callback never waits for queue space or enters the router.

The raw domain has no Eio scheduler. Cancelling its caller cannot by
itself interrupt a native wait. The consumer's finalizer marks shutdown,
signals a version-zero source and wakes the loop. The source remains
pending if the request arrives before the loop starts waiting.
Its perform callback stops the loop on the owning thread. A mutex
serializes publication and withdrawal of the stop closure with requests.
The notification callback never takes this mutex. Source invalidation
and client disposal happen before their OCaml callbacks lose their roots.

See Apple's [source signaling contract](https://developer.apple.com/documentation/corefoundation/cfrunloopsourcesignal%28_%3A%29)
and the installed Eio interfaces for
[domain management](https://ocaml-multicore.github.io/eio/eio/Eio/Domain_manager/index.html)
and [semaphores](https://ocaml-multicore.github.io/eio/eio/Eio/Semaphore/index.html).

## Measurements

On macOS 27.2.1 arm64, OCaml 5.5.2, Eio 1.7 and ctypes 0.24.0, both
modes observed all 40 transitions on each of two runs. Each run covered
ten additions and ten removals per endpoint direction. All times are
milliseconds. These are control-path measurements.

| Mode | Run | Call → snapshot p50 | p95 | Max |
| --- | ---: | ---: | ---: | ---: |
| Event | 1 | 253.4990 | 255.6190 | 268.7930 |
| Poll | 1 | 305.8985 | 307.5390 | 308.2620 |
| Event | 2 | 253.9795 | 254.8830 | 255.2060 |
| Poll | 2 | 305.9700 | 308.0060 | 310.3710 |

[Probe](probe.ml) samples a monotonic clock around the native call,
inside the callback, after the consumer wakes and after it verifies the
expected endpoint ID. The second event run gave these distributions.

| Interval | p50 | p95 | Max |
| --- | ---: | ---: | ---: |
| Native call duration | 0.1795 | 0.3030 | 0.3920 |
| Call start → notification | 251.3465 | 251.9690 | 252.2790 |
| Notification → Eio consumer | 0.0735 | 0.2780 | 0.7830 |
| Call start → verified ID list | 253.9795 | 254.8830 | 255.2060 |

Most elapsed time preceded callback execution. This does not identify
the cause of that interval. The polling control sleeps 100 ms before
each zero-timeout pump and starts each transition just after the previous
one completes. Its phase is correlated with the workload. The roughly
52 ms median difference is specific to this experiment. A real device
may be added at any point in the polling period.

- Both event runs recorded 80 notifications for 40 transitions and zero
  additional notifications during a one-second quiet window. The probe
  does not measure OS wake-ups or CPU usage.
- `--burst` held the consumer for 600 ms after each batch. Creating eight
  sources produced nine notifications and one pending token. Removing
  them produced nine more and one pending token. Both snapshots matched.
- `--cancel` cancelled a waiting consumer in ten fresh processes. All ten
  owners joined. Cancellation through join took 1.395 to 5.133 ms.
  This covers idle cancellation, not forced USB removal.

## Integration decision

Keep the native observer separate from the packet relay. Start it before
any other MIDI client and use its signal to request a complete snapshot.
The existing router can continue consuming `Router.Changed`. The bridge
does not identify the changed endpoint. Unrelated topology changes can
also wake the consumer, so every observation checks the expected ID.

The observer-based router wakes on quit, reload and topology changes.
A separate one-second tick handles retries and plain-mode errors. The
additional domain has a cost that needs measurement with the TUI and
live traffic. This prototype does not test packet latency, physical USB
hot-plug, complete route reconciliation or long-running stability.

## Router smoke test

Run this in fish from the project root. Wait for the generated plan
before starting the router. Press `q` after two connection cycles.

```fish
set plan (mktemp)
_build/default/experiments/runloop/probe.exe --pair >$plan &
for i in (seq 100)
    test -s $plan; and break
    sleep 0.05
end
test -s $plan; and _build/default/bin/main.exe start --runloop -c $plan
```

The fixture creates a unique source and destination twice, one second
apart, without sending packets. Both text and interactive modes observed
reconnection. In a separate text run an invalid reload retained the
previous plan. SIGTERM and interactive quit both stopped the router.
