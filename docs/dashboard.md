# Dashboard architecture

[User controls](routing.md#live-dashboard) ·
[Runtime architecture](architecture.md#domains-and-fibers) ·
[Rendering tests](../test/screen/test_screen.ml)

The closest description is **event-driven Model–View–Controller (MVC)
with incremental terminal rendering**. The terminal owns a mutable
presentation model. Keyboard actions and incoming observations change
that model. Views read it and build a frame. A separate renderer compares
the frame with its predecessor and writes the difference.

This is a description of responsibilities. There is no MVC framework,
template interpreter or binding engine. The views are OCaml functions.
The router owns the actual MIDI connections. The dashboard owns what
the user sees, including snapshots that may lag behind the router.

## How the parts fit

| Responsibility | Code |
| --- | --- |
| Model | [Dashboard_model](../bin/dashboard_model.ml) |
| Domain data | [Tracker](../domain/tracker.ml) |
| Controller | [Dashboard](../bin/dashboard.ml) |
| Views | [Dashboard_view](../bin/dashboard_view.ml) |
| Tracker views | [Tracker_view](../bin/tracker_view.ml) |
| Styling | [Dashboard_theme](../bin/dashboard_theme.ml) |
| Renderer | [Screen](../bin/screen.ml) |
| Application | [App](../bin/app.ml) |

```mermaid
flowchart LR
    subgraph Router["Routing domain"]
        Relay["Relay activity"] --> Collect["collect"]
        Status["Route reports and warnings"]
        Controls["App.controls"]
    end
    Collect --> Box["Bounded atomic mailbox"]
    Status --> Box
    subgraph UI["Terminal domain by default"]
        Keys["keys / decode"] --> Handle["handle / execute"]
        Handle --> Model["Dashboard_model.state"]
        Tick["tick / consume"] --> Model
        Model --> Visible["visible"]
        Visible --> View["Dashboard_view.draw"]
        View --> Frame["Screen.t"]
        Frame --> Diff["Screen.diff"]
        Old["Previous frame"] --> Diff
        Diff --> Out["present / stdout"]
    end
    Box --> Tick
    Handle -->|"reload or quit"| Controls
```

The arrows show data flow. The controller explicitly schedules drawing.
Changing a field does not notify the view automatically.

### Why MVC is the closest fit

The [Elm architecture](https://guide.elm-lang.org/architecture/) is a
useful comparison. In a typical Model–View–Update design, messages go
through a central update function that returns the next model. Here
`handle`, `execute` and `consume` update state in place. The controller
can invoke callbacks directly. The tracker itself is functional, but
there is no single pure update for the whole application.

There is also no observable view model or automatic two-way binding as
in many MVVM designs. The separation of queries and commands described
in [reconciliation](architecture.md#separate-queries-and-commands)
applies to the router. Selecting a page issues no routing command.

## Follow two events

### A user presses Tab

1. The input fiber feeds bytes into the persistent Notty decoder.
   Outside command entry, `decode` turns Tab into `Toggle_routes`.
2. On the routing page, `handle` calls `toggle_routes`. It flips the
   tree flag and resets both scroll offsets. The route list is unchanged.
3. At the end of the input batch, the controller draws once. The view
   chooses the tree or the matrix from the same route snapshot.
4. `present` writes any changed fields and retains the new frame.

Compare this with pressing **r**. The controller calls the reload
callback, which sets a pending flag and wakes the routing loop. The
console acknowledges the request immediately. A later report or warning
communicates the result. The keyboard handler never opens a MIDI port.

### A note reaches a source with five destinations

```mermaid
sequenceDiagram
    participant C as CoreMIDI callback
    participant D as Destinations
    participant A as Relay counters
    participant R as Routing domain
    participant B as Atomic mailbox
    participant U as Terminal domain
    C->>D: Forward packet list to each destination
    C->>A: Record source activity if monitoring is enabled
    R->>A: Drain per-source counters and traces
    R->>B: Publish one sample per source
    U->>B: Exchange batch for empty batch
    U->>U: Apply routes, samples and warnings
    U->>U: Check visible state, draw and compare frames
```

The relay forwards the packet before collecting display data. Five
destinations still produce one source sample. A cyan line means recent
input activity. It cannot confirm delivery or audio output at the synth.

The sampler and refresh fiber each sleep for 100 ms between iterations.
They run independently. This interval is neither a MIDI scheduling
quantum nor a bound on display latency. The default configuration isolates
terminal writes in a separate Eio domain. A blocked terminal can delay
keyboard handling and shutdown. See the
[PTY test](stress.md#isolated-terminal-domain).

## Bounded state and hold

| Data | Retention |
| --- | --- |
| Unconsumed mailbox | Latest route snapshot, ten batches and 100 warnings |
| Source activity | Ten frames per source, last three for indicators |
| Tracker trace | First 256 events per input per drain, plus an overflow flag |
| Console events | Latest 16 transport or PC events per input per drain |
| Console display | Latest 100 entries |
| Tracker | 1,024 steps keyed by source reference and MIDI channel |

The sampler drains the relay once. If publication races with the UI,
only the pure mailbox update is retried. The consumer atomically takes
the current batch, applies the latest route report first, then replays
samples and warnings oldest first within each group. A slow display can
lose intermediate observations. No terminal frames queue up.

Space retains a shallow snapshot. The route list, history map, log and
tracker rows can be shared because their contents are immutable.
`visible` combines these retained values with current navigation state.
The live model continues consuming batches. Clearing the log explicitly
clears both copies. Releasing hold returns to live data immediately.

Pattern and timeline share a tracker and preserve the time offset when
switching between them. Six pulses from one selected Clock source form
one step. The 1,024 steps are a summary, not a lossless MIDI recording.
See [dashboard semantics](routing.md#live-dashboard) for event priority.

## How a frame becomes terminal output

The view allocates a fresh frame, then fills it with single-row Notty
images at terminal cell coordinates. The frame is mutable during assembly.
Once handed to the renderer, it must stay unchanged. `Dashboard.draw`
times preparation and presentation separately for diagnostics.

**First decision — build a frame?** On a timer tick, a resize or missing
previous frame forces a draw. Otherwise a held display skips the refresh.
In live mode a route report or log change requests a draw. The remaining
checks depend on the page. Routes compares activity histories, the two
tracker views compare rows, tempo, overflow and Clock source, and the
console needs no additional data. Key batches can request a draw directly.

**Second decision — write any bytes?** The core of `present` is small.

```ocaml
let present ui frame =
  let output = Screen.diff ui.previous frame in
  if not (String.is_empty output)
  then (
    Stdio.Out_channel.output_string Stdio.stdout output;
    Stdio.Out_channel.flush Stdio.stdout);
  ui.previous <- Some frame
```

| Change | Renderer response |
| --- | --- |
| Equal geometry and equal images | Emit nothing |
| Same positions and widths, changed image | Paint just that field |
| Field geometry or count changes | Recompose the row over spaces |
| First frame or terminal resize | Clear once and draw the new geometry |

Single-row fields must not overlap. Keep insertion order and widths
stable. A changing value inside a padded field then leaves neighboring
labels untouched. The renderer removes erase-to-end-of-line sequences
from field output so updating a meter cannot erase a second meter.
It wraps nonempty writes in synchronized output mode 2026 and parks
the hidden cursor on the command row.

## Adding a field or view

1. Identify the owner of the data. Derive values from the existing
   snapshot where possible. Keep CoreMIDI calls outside the view.
2. For new state, decide whether it stays live during hold. Check
   `freeze`, `visible` and the page comparison in `same_page`. A missing
   comparison can leave the display stale until the next keypress.
3. Put application text in [messages.tsv](../domain/messages.tsv).
   Measure terminal cells instead of UTF-8 bytes. Use `clip` for names
   and `fill` for stable geometry.
4. For a new page, wire its action, navigation bounds, tab, footer and
   draw dispatch. Test the 56 × 9 minimum as well as a wide terminal.
5. Add a frame test in [test_screen.ml](../test/screen/test_screen.ml).
   Compare the ANSI output for an unchanged frame, a single changing
   value, a shorter label and a resize. Run `make test` in both locales.

## When a toolkit would help

The current layout is a good fit for a fixed set of dense, frequently
updated grids. A text template can produce a string, but midipatch still
needs display-cell widths, keyboard handling and incremental painting.

- [Nottui and Lwd](https://github.com/let-def/lwd) are candidates for
  reactive widgets such as expandable trees or editable forms. A trial
  should test how to keep the current terminal ownership and redraw rules.
- [Mosaic](https://github.com/invariant-hq/mosaic) provides an Elm-style
  runtime and layout via Toffee. It is worth evaluating if the application
  needs flexible panels or a central message-driven update function.

Neither toolkit is a dependency. Before changing the renderer, compare
bytes written for a meter change, resize behavior, input latency under
blocked output and Clock measurements against the existing implementation.
