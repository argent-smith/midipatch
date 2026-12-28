# midipatch architecture

midipatch routes MIDI between named CoreMIDI endpoints on macOS. Its
central design decision is to keep **packet delivery independent of the
control loop**. A native callback forwards each packet list using a
snapshot of the current routes. An OCaml fiber owns changes to that
snapshot. A slow topology refresh can delay a reconnection without
making every note wait for the next refresh.

Read this guide alongside the [command reference](routing.md), the
[odoc chapter](architecture.mld) and the [measurement log](stress.md).
Run `make doc-open` for the local API and annotated sources. The diagrams
below use Mermaid. The OCaml excerpts come from the linked files and
assume the surrounding modules and local bindings.

## Reading paths

| Question | Start here |
| --- | --- |
| What does the router actually send? | [Packet delivery](#packet-delivery) |
| What runs on each domain? | [Domains and fibers](#domains-and-fibers) |
| How does the TUI update? | [Dashboard architecture](dashboard.md) |
| How does hot-plug work? | [Notifications](#notifications) |
| What survives a failed reload? | [Reconciliation](#reconciliation) |
| Why mix Base and Stdlib? | [Library choices](#library-choices) |
| What was measured? | [Measurement boundaries](#measurement-boundaries) |
| How do notifications wake Eio? | [Native run loop](#native-run-loop) |

## A routing example

Consider a controller, a hardware MIDI processor and two synthesizers.
CoreMIDI calls a readable endpoint a **source** and a writable endpoint
a **destination**. The processor exposes one of each under the same name.
The following names are illustrative. Substitute exact names from
`make devices` before using a configuration on hardware.

```json
{
  "devices": {
    "keys": "Controller",
    "hub": "Processor A",
    "a": "Synth A",
    "b": "Synth B"
  },
  "routes": [
    {"from": "keys", "to": ["hub"]},
    {"from": "hub", "to": ["a", "b"]}
  ]
}
```

```mermaid
flowchart LR
    K[Controller source] -->|Route 1| W[Processor A destination]
    W -. Hardware processing .-> R[Processor A source]
    R -->|Route 2| A[Synth A destination]
    R -->|Route 3| B[Synth B destination]
```

The example expands to three named edges. A note sent to the processor
and a note returned by it enter the relay in separate callbacks.
The dotted arrow belongs to the device. Its preset can transform or
suppress messages. midipatch forwards the received bytes and does not
program the processor. A program change selecting a scene is MIDI traffic.
It does not tell midipatch to reload its configuration.

The application has three views of the same graph.

| Representation | Example | Lifetime |
| --- | --- | --- |
| Named edge | Processor A → Synth B | Accepted configuration |
| Resolved pair | Source 7 → destination 42 | Current port snapshot |
| Owned connection | Relay pair or system Thru handle | Until release |

If Synth B returns as destination 57, the named edge stays the same.
The new concrete pair requires a new connection. Keeping these views
separate also lets the UI show a configured route while its port is absent.

## Modules and dependencies

Arrows point from a consumer to a dependency. The graph shows the main
runtime boundaries. PPX runs during compilation.

```mermaid
flowchart TB
    CLI["bin · Main, App, Dashboard"] --> Router["lib · Router"]
    CLI --> MIDI["core_midi · Client, Session, Relay"]
    CLI --> Tools["Cmdliner, Eio, Notty, Stdio"]
    CLI --> Domain["domain · Patch_domain"]
    Router --> Domain
    MIDI --> Domain
    MIDI --> FFI["Ctypes and Foreign"]
    FFI --> Mac["CoreMIDI and Core Foundation"]
    Domain --> JSON["Yojson and decoder runtime"]
    Domain --> Base
    Router --> Base
    MIDI --> Base
    Base --> Stdlib
    Tests["test · Alcotest and Eio"] --> Router
    Tests --> Domain
```

- [Patch_domain](../domain/dune) validates data, computes changes and
  analyzes captured timestamps. It has no dependency on Eio or CoreMIDI.
- [Router](../lib/router.mli) owns handles and defines the order of effects.
  It accepts functions for queries, commands, events and reporting.
- [Client](../core_midi/client.mli) exposes typed ports and two backends.
  [Bindings](../core_midi/bindings.ml) loads the native frameworks when a
  session starts. The offline configuration check needs no MIDI client.
- [Main](../bin/main.ml) parses a deferred command. [App](../bin/app.ml)
  supplies a clock, configuration reader, watcher and backend to the
  control loop. [Dashboard](../bin/dashboard.ml) adds optional UI fibers.

## Packet delivery

The default backend creates one native input port and one output port per
relay. The input port subscribes once to each active source. An opaque
context tag identifies the source. It is never dereferenced as a pointer.
The following sequence shows one callback for a source with two targets.

```mermaid
sequenceDiagram
    participant M as CoreMIDI
    participant R as Relay.receive
    participant F as Atomic feed map
    participant O as Output port
    participant A as Activity
    M->>R: Borrowed packet list and source tag
    R->>F: Read one snapshot
    F-->>R: Feed for this source
    loop Each destination in attachment order
        R->>O: MIDISend with original packet list
        O-->>R: Native status
        opt Nonzero status
            R->>R: Record latest error and continue
        end
    end
    opt Monitoring enabled
        R->>A: Parse payloads and update counters
    end
    R-->>M: Return from callback
```

The send loop in [Relay.forward](../core_midi/relay.ml) makes the order
explicit.

```ocaml
let forward send failure packets feed =
  List.iter feed.destinations ~f:(fun destination ->
    let code = send destination packets in
    if code <> 0
    then Atomic.set failure
      (Some (Error.createf "MIDISend %d (%d)" destination code)));
  Option.iter feed.activity ~f:(fun activity ->
    Packet.iter packets ~f:(fun _ bytes -> push activity bytes))
```

**Synchronous submission** means a slow call can delay the next call in
the same loop. Return from `MIDISend` establishes neither physical arrival
nor the time at which a synthesizer produces sound. The callback adds no
application queue and starts no Eio fiber per message. It passes the
original list to each destination before parsing data for monitoring.
The borrowed pointer must not escape the callback.

Configuration order controls reporting. [Reconcile.diff](../domain/reconcile.ml)
orders new pairs by their concrete route comparator.
[Relay.connect](../core_midi/relay.ml)
appends each destination. Surviving destinations keep their positions.
For example, if A precedes B and only A reconnects, B can precede A
afterwards. Do not rely on JSON order for inter-device synchronization.

### Publishing a route change

```ocaml
let connect t source destination =
  let feeds = Atomic.get t.feeds in
  let feed =
    match Map.find feeds source with
    | None -> subscribe t source destination
    | Some feed ->
      { feed with destinations = feed.destinations @ [ destination ] }
  in
  Atomic.set t.feeds (Map.set feeds ~key:source ~data:feed)
```

Only the router writes the map. A read followed by a write is safe here
because writers are serialized. Adding a second writer would allow two
updates based on the same old map to overwrite one another.

A callback already holding the previous feed can finish sending to a
removed destination. A callback arriving during the first subscription
can see no published feed yet. Atomic publication covers one map update.
A reload involving several pairs can expose intermediate topologies.

The relay stores the latest unread callback error in one atomic cell.
Several failures can overwrite one another. A drain consumes an error
before exchanging activity frames. The dashboard reads one frame per
source, so fan-out to five outputs does not multiply the input count by
five. The counters describe observed traffic, not delivery acknowledgments.

## Domains and fibers

A domain can execute OCaml code in parallel with another domain. Fibers
on one domain cooperate at suspension points. The diagram describes the
default interactive session. It makes no assumption about CPU affinity.

```mermaid
flowchart TB
    subgraph D0["Initial OCaml domain"]
        Main["Eio_main.run"]
        Read["Registered foreign read callback"] --> Send["Sequential MIDISend"]
    end
    subgraph D1["Managed domain"]
        Scope["Dashboard switch"] --> Router["Routing fiber"]
        Scope --> Collect["Sample activity"]
        Flags["Stop and reload flags"]
        Flags --> Router
    end
    subgraph Observer["Notification domain"]
        Watch["CFRunLoop"] -->|Topology change| Flags
    end
    subgraph D2["Terminal domain"]
        Keys["Keyboard"] --> Model["Local view state"]
        Tick["Refresh"] --> Model
        Model --> Output["Notty output"]
    end
    Scope -->|Domain manager| Keys
    Keys --> Flags
    Main -->|Domain manager| Scope
    Router -->|Publish| Map["Atomic feed map"]
    Map -->|Snapshot| Read
    Send -->|After fan-out| Activity["Activity and error cells"]
    Activity -->|Drain| Collect
    Collect --> Batch["Atomic batch"]
    Router --> Batch
    Batch -->|Take| Tick
```

[Main.launch](../bin/main.ml) selects the execution policy before creating
the client. This keeps creation and run-loop servicing together.

```ocaml
let launch (mode, run) =
  Eio_main.run (fun env ->
    let sleep = Eio.Time.Mono.sleep (Eio.Stdenv.mono_clock env) in
    let run = run ~mgr:(Eio.Stdenv.domain_mgr env) in
    match mode with
    | Main -> run ~sleep
    | Separate ->
      Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () -> run ~sleep))
```

| Mode | Control session | Packet delivery | Activity |
| --- | --- | --- | --- |
| TUI / 4D (default) | Router, UI, observer | Callback on domain zero | Enabled |
| TUI / 3D | Isolated router and TUI | Callback on domain zero | Enabled |
| TUI / 1D | Initial domain | Same callback path | Enabled |
| Plain | Initial domain | Same callback path | Disabled |
| System Thru | Initial domain | Native Thru connection | Disabled |

`make run RUNLOOP=0` selects the three-domain dashboard.
`make run SINGLE_DOMAIN=1` selects the comparison mode in an interactive
terminal. `make run PLAIN=1` skips the dashboard. Redirected streams or an
unsuitable terminal also select plain output. The legacy
`start --system-thru` path uses native handles and bypasses the relay.

[Dashboard.start](../bin/dashboard.ml) scopes the sampler and terminal
to the routing session. The default configuration below creates a
managed domain for the terminal. The comparison mode runs it locally.

```ocaml
let start ~ui_mgr ~runloop monitor ~sleep ~quit ~reload run =
  let box = Atomic.make empty in
  let domains = (if Option.is_some ui_mgr then 3 else 1) + Bool.to_int runloop in
  let display = terminal ~domains ~sleep ~quit ~reload box in
  let launch () =
    match ui_mgr with
    | None -> display ()
    | Some mgr -> Eio.Domain_manager.run mgr display
  in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork_daemon ~sw launch;
    Eio.Fiber.fork_daemon ~sw (collect ~sleep box monitor);
    run ~report:(report box) ~warn:(warn box))
```

Only the router drains the relay. The terminal takes a batch with
`Atomic.exchange` every 100 ms. A publication race retries the pure
batch update without repeating the destructive drain. At most one
route snapshot, ten frames and 100 warnings remain pending. A slow
display can miss intermediate states. No rendered images accumulate.

After fan-out, the relay timestamps tracker events in host milliseconds.
[Activity](../domain/activity.ml) retains the first 256 events per input
per drain, while counters continue. [Tracker](../domain/tracker.ml) merges
the traces by timestamp and groups them by source reference and channel.
Only one input advances the grid, so a returned Clock cannot double the
tempo. The first ticking route wins until it disappears or misses five
samples. Start from that input resets the grid.

[Dashboard_model](../bin/dashboard_model.ml) owns the last 1024 steps.
Pattern and timeline project those same immutable rows. Holding the
display retains a snapshot while the terminal continues draining the
mailbox. No keyboard navigation command needs a CoreMIDI call.

The [dashboard guide](dashboard.md) traces the event-driven MVC design,
including keyboard actions, held snapshots and incremental rendering.
The terminal domain owns the model, keyboard decoder and Notty calls.
[Screen.diff](../bin/screen.ml) compares positioned Notty fields with
the previous frame. Stable rows emit nothing. Changed geometry replaces
one padded row so shorter labels leave no stale text. A resize invalidates
the whole frame. The encoder suppresses Notty's erase-to-end-of-line
sequence inside fields and groups writes with synchronized output
(mode 2026). The hidden cursor returns to the command row after updates.
Incremental updates also work on terminals that ignore mode 2026.
A blocked write delays keyboard input and can delay joining the domain
on exit. Process signals can still reach the routing fiber. Synchronous
configuration reads and native calls can still delay routing.
See the [PTY experiment](stress.md#isolated-terminal-domain).

## Notifications

The read callback for MIDI bytes and the notification callback for
topology changes have different responsibilities. A native notification
means the last snapshot may be stale. It cannot say which configured
connections should be torn down without another query.

The default interactive session uses the [native run loop](#native-run-loop).
The following walkthrough covers the polling fallback (`--no-runloop`).

[Session.notifications](../core_midi/session.ml) creates a private atomic
boolean shared by two closures. The notification closure sets the flag.
The other closure services the run loop and consumes the flag.

```ocaml
let changed () =
  pump ();
  Atomic.exchange pending false
```

The exchange returns the old value and clears the cell in one operation.
Three changes before the exchange can produce a single positive result.
A later change can set the flag again. A separate atomic cell in
[App.controls](../bin/app.ml) stores a request to reload the file.

```mermaid
sequenceDiagram
    participant H as Hardware
    participant A as App.next_event
    participant W as Client.changed
    participant C as Native run loop
    participant R as Router
    R->>A: wait for a control event
    H-->>C: Synth B disappears
    A->>A: Resume after Eio sleep
    A->>W: Check topology
    W->>C: Pump with zero timeout
    C-->>W: Notification sets topology flag
    W->>W: Exchange flag with false
    W-->>A: true
    A-->>R: Changed
    R->>R: Resolve current plan against a new snapshot
    alt Successful snapshot with B absent
        R->>R: Remove pair for B and retain A
    else Snapshot failed
        R->>R: Keep previous handles and schedule retry
    end
```

This is one possible ordering. The callback may have run during an
earlier pump. The flag keeps that fact until the next exchange.
[App.next_event](../bin/app.ml) defines the priority of pending work.

```ocaml
let rec next_event client ~sleep ~stopped ~pending ~poll file remaining =
  sleep 0.1;
  if Atomic.get stopped
  then Router.Stop
  else if Atomic.exchange pending false
  then Router.Reload (load file)
  else if Midi.changed client
  then Router.Changed
  else if remaining = 1
  then (
    poll ();
    Router.Idle)
  else next_event client ~sleep ~stopped ~pending ~poll file (remaining - 1)
```

| Priority | Trigger | Control decision |
| --- | --- | --- |
| 1 | Quit, SIGINT or SIGTERM | Stop and release handles |
| 2 | Reload command, reload key or SIGHUP | Read and validate a candidate |
| 3 | Topology flag | Resolve the accepted plan again |
| 4 | Ten quiet ticks | Drain plain-mode errors and consider a retry |

Setting a flag does not wake the fiber. The nominal check interval is
100 ms. Healthy idle ticks skip endpoint enumeration. A connection error
can trigger another reconciliation after roughly one quiet second.
Neither interval is a deadline. Neither is a delay added to each packet.

### From flags to a router event

The lowercase `changed` and uppercase `Changed` in the same branch play
different roles. In [App](../bin/app.ml), `Midi` aliases `Core_midi.Client`.
Calling [`Midi.changed client`](../core_midi/client.ml) runs the watcher's
closure and returns a Boolean. If it returns `true`, `App.next_event`
returns `Router.Changed` to the waiting router. This is a value of the
[router's event type](../lib/router.mli).

```ocaml
type event =
  | Idle
  | Changed
  | Reload of Plan.t Or_error.t
  | Stop
```

Only `Reload` carries a payload. Constructing `Changed` performs no I/O.
[Router.next_plan](../lib/router.ml) matches it and returns `Some current`,
so the next reconciliation resolves the accepted plan without reading
the file. Eio suspends the fiber inside `sleep`. The events themselves
are ordinary OCaml values that a test can supply from a list.

```mermaid
flowchart TD
    Quit["Quit key, SIGINT or SIGTERM"] --> StopFlag["App.controls: stopped"]
    Reload["Reload key, command or SIGHUP"] --> FileFlag["App.controls: pending"]
    Native["MIDINotifyProc"] --> PortFlag["Session.notifications: pending"]
    Timer["Eio sleep completes"] --> Check["App.next_event checks flags in order"]
    StopFlag -.->|1. Read| Check
    FileFlag -.->|2. Consume| Check
    PortFlag -.->|3. Consume via Midi.changed| Check
    Check -->|Stop requested| Stop["Stop"]
    Check -->|Reload requested| Load["Reload with the file result"]
    Check -->|Topology flag was set| Changed["Changed"]
    Check -->|Ten quiet ticks| Idle["Idle"]
    Check -->|Earlier quiet tick| Timer
```

The dashed arrows represent flag reads. Only the timer resumes this
wait. The two cells named `pending` belong to different closures.
[Bindings.poll_changes](../core_midi/bindings.ml) services the creating
thread's run loop with a zero timeout before the topology flag is consumed.

| Topology flag before | Result of `Midi.changed` | Flag after exchange |
| --- | --- | --- |
| `false` | `false` | `false` |
| `true` | `true` | `false` |

For example, suppose a reload is requested while the topology flag is
already set. The reload branch consumes only the file flag and returns
immediately. On the next tick without a stop or reload, the watcher can
still return `true`. This can cause a second snapshot even if the reload
already picked up the device change. If the ready endpoint pairs still
match the owned pairs, [Reconcile.diff](../domain/reconcile.ml) produces
no connection commands.

## Reconciliation

### Separate queries and commands

The project uses command/query separation inside one process. It keeps
a named plan, a report of availability and a resource table. There is no
persistent event log. [App.serve](../bin/app.ml) injects the boundary
functions into a router that can also run against test doubles.

```ocaml
let serve ~ui_mgr ~watch client ~sleep ~commands ~dashboard ~poll file initial =
  Eio.Switch.run (fun sw ->
    let wake = Eio.Condition.create () in
    let notify () = if Option.is_some watch then Eio.Condition.broadcast wake in
    let quit, reload, stopped, pending = controls sw notify in
    let wait =
      match watch with
      | None -> fun () -> next_event client ~sleep ~stopped ~pending ~poll file 10
      | Some await -> event_wait sw ~sleep ~wake ~stopped ~pending ~poll file await
    in
    let run ~report ~warn =
      Router.serve ~snapshot:(snapshot client) ~commands ~initial ~wait ~report ~warn
    in
    match dashboard with
    | None -> run ~report ~warn
    | Some relay ->
      Dashboard.start
        ~ui_mgr
        ~runloop:(Option.is_some watch)
        relay
        ~sleep
        ~quit
        ~reload
        run)
```

| Argument | Responsibility | Failure behavior |
| --- | --- | --- |
| `snapshot` | Read ports and resolve names | Keep existing ownership |
| `commands.connect` | Acquire one pair | Stop adding and roll back this batch |
| `commands.disconnect` | Release one handle | Keep failed handle for retry |
| `wait` | Supply the next control event | Exceptions unwind through cleanup |
| `report` | Publish availability | Ownership saved before reporting |
| `warn` | Surface recoverable errors | Expected to return normally |

[Client.ports](../core_midi/client.ml) retries a failed native lookup
once by taking a complete snapshot again. It avoids publishing a partial
port list if a device disappears between enumeration and property access.
[Plan.resolve](../domain/plan.ml) indexes each direction independently.

```ocaml
let resolve plan ~sources ~destinations =
  let src = Endpoint.index sources
  and dst = Endpoint.index destinations in
  List.map plan ~f:(fun e ->
    Or_error.map2
      (Endpoint.find src e.source)
      (Endpoint.find dst e.destination)
      ~f:(fun s d -> e, Route.availability s d))
  |> Or_error.combine_errors
```

An absent destination yields `Ok None` from the lookup and a valid
`Missing_destination` state if the source exists. An ambiguous display
name yields an error. When both sides are ambiguous, `Or_error.map2`
preserves both diagnostics. The outer `combine_errors` collects failures
across the plan. No connection has been edited at this point.

### Prepare, acquire and retire

[Router.prepare](../lib/router.ml) validates the temporary graph before
issuing commands.

```ocaml
let prepare ~snapshot state plan =
  Or_error.try_with_join (fun () -> snapshot plan)
  >>= fun routes ->
  let live = Map.data state.active |> List.map ~f:fst in
  Plan.acyclic (live @ Plan.edges plan)
  >>| fun () -> routes, Reconcile.diff state.active routes
```

Suppose the live edge is A → B and the candidate contains B → A.
Each plan alone is acyclic. Opening B → A before retiring A → B would
temporarily create a cycle. The union check rejects that transition.
Stop the old session before applying such a reversal. The check sees
configured names and owned edges only. External MIDI applications and
hardware loops remain outside its model.

```mermaid
flowchart TD
    Start[Initial plan] --> Query[Query complete snapshot]
    Query --> Valid{Snapshot and union valid?}
    Valid -->|No| Error[Preserve previous plan]
    Valid -->|Yes| Diff[Compute add and remove sets]
    Diff --> Add[Acquire additions in order]
    Add --> OK{All acquired?}
    OK -->|No| Back[Release only new handles in reverse order]
    Back --> Error
    OK -->|Yes| Remove[Attempt every obsolete release]
    Remove --> Commit[Accept plan and retain failed handles]
    Commit --> Report[Report first or changed availability]
    Error --> First{Startup?}
    First -->|Yes| Exit[Cleanup and exit]
    First -->|No| Warn[Warn and retry later]
    Warn --> Wait[Wait for event]
    Report --> Wait
    Wait -->|Stop| Exit
    Wait -->|Changed or retry| Query
    Wait -->|Reload| Load[Use validated candidate or keep current plan]
    Load --> Query
    Wait -->|Healthy idle| Wait
```

The diagram omits warning output on release and validation errors.
The decision to retry depends on the previous reconciliation result.
In particular, an invalid file is reported and the current plan is
refreshed. A successful refresh does not schedule another file read.

```ocaml
let rec next_plan ~wait ~retry ~warn current =
  match wait () with
  | Stop -> None
  | Idle when not retry -> next_plan ~wait ~retry ~warn current
  | Idle | Changed -> Some current
  | Reload candidate ->
    Result.iter_error candidate ~f:warn;
    Some (Stdlib.Result.value candidate ~default:current)
```

A valid file can still fail during acquisition. If adding C succeeds
and adding D fails, the router releases C and preserves the older plan.
If releasing C also fails, it keeps that handle in the ownership map.
A later diff can try to release it again. When all additions succeed
but an obsolete release fails, the new plan is already accepted.
A UI row reports name resolution, so it cannot certify that all older
handles have been retired.

### Ownership and shutdown

```mermaid
flowchart TB
    Client[Session.with_session] --> Signals[App switch]
    Signals --> UI[Dashboard switch in interactive mode]
    UI --> Loop[Router.serve]
    Loop --> Release[Release owned routes]
    Release --> Daemons[Cancel keyboard and refresh daemons]
    Daemons --> Term[Release terminal]
    Term --> Restore[Restore signal handlers]
    Restore --> Dispose[Dispose native client]
```

The diagram follows normal interactive shutdown. Plain mode skips the
dashboard scope. The router updates its ownership log before reporting
or waiting. On normal exit it combines cleanup errors with the result.
Its finalizer retries outstanding handles and warns on remaining errors.
An exception or fiber cancellation also runs the finalizer. A final
failed release cannot be assumed to have succeeded.

[Session.scoped](../core_midi/session.ml) applies a second lifetime
boundary around the native resource.

```ocaml
let scoped acquire f =
  let open Or_error.Monad_infix in
  Or_error.try_with acquire
  >>= fun (resource, close) ->
  let status = ref (Ok ()) in
  let result =
    Stdlib.Fun.protect
      (fun () -> f resource)
      ~finally:(fun () -> status := Or_error.try_with close)
  in
  Or_error.map2 result !status ~f:(fun value () -> value)
```

The client retains foreign read closures through native disposal.
[Bindings](../core_midi/bindings.ml) releases the OCaml runtime lock
around operations such as source attachment and detachment that can
wait for a callback. The callback itself must acquire the runtime.
Holding the lock across both sides of that wait risks a deadlock.

## Library choices

Use the dependency list in the relevant Dune stanza and the local
`open` declarations to identify the API in use. In application code
`open Base` makes names such as `List`, `Map` and `Result` refer to
Jane Street modules. The project does not depend on Jane Street Core
or Async. `Core_midi` is the project's own adapter to macOS.

| Need | Choice | Example |
| --- | --- | --- |
| Ordered data transformations | Base | `List.map`, `Map.filter_keys` |
| Expected failures | Base.Or_error | `Plan.resolve` |
| Explicit branch handlers | Stdlib.Result | `Router.apply` |
| Shared state | Atomic | `Relay.receive`, `Session.notifications` |
| Bytes and signals | Stdlib and Unix | `String.get_int64_ne`, `Sys.signal` |
| Text output | Stdio | CLI reports and diagnostics |
| Concurrency and time | Eio | Managed domains, switches and sleeps |
| Terminal rendering | Notty | Cell widths, cropping and image composition |
| FFI | Ctypes and Foreign | Native handles and callbacks |
| Code generation | PPX | Comparisons, enumeration and JSON decoders |

### Type identity and error composition

[Endpoint](../domain/endpoint.ml) creates distinct abstract types for
readable and writable IDs. [Route](../domain/route.ml) derives comparison
for the pair and builds a comparator witness. The same ordering drives
the maps of desired routes and owned handles.

```ocaml
module T = struct
  type t =
    { source : Source.t
    ; destination : Destination.t
    }
  [@@deriving compare, equal, sexp_of]
end

include T
include Comparator.Make (T)
```

`Base.Result.t` and `Stdlib.result` share a representation and type.
`'a Or_error.t` specializes the error payload to `Error.t`. The choice of
combinator follows the dependency between operations.

- Use `>>=` for dependent steps such as decoding JSON before expanding
  device aliases. Use `>>|` for a successful value transformation.
- Use `Or_error.map2` and `combine_errors` when independent diagnostics
  matter. These operations do not start parallel fibers.
- Use `List.fold_result` when order and early termination matter. In
  [Router.apply](../lib/router.ml), `Result.map_error` attaches partial
  ownership to the failure. `Stdlib.Result.fold` chooses commit or rollback
  with labeled handlers and requires no conversion.
- Match on domain events when different constructors imply different
  actions. The four branches of `next_plan` make the retry policy visible.

`ppx_jane` generates `Plan.equal_routes` for change detection and
`all_of_backend` for benchmark enumeration. `ppx_yojson_conv` decodes
the raw schema. [Config](../domain/config.ml) still checks duplicate
device keys, blank names and references before graph validation.
The compiler generates these helpers. The scheduler has no role in
choosing comparators or accumulating validation errors.

### Building a deferred command

[Main](../bin/main.ml) and [Stress_test](../bin/stress_test.ml) use
Cmdliner 1.3 or later. A value of type `int Term.t` describes how to
obtain an integer from the command line. The integer becomes available
to the body of the binding when Cmdliner evaluates the term.

```ocaml
let term config =
  let open Term.Syntax in
  let+ file = config
  and+ baseline = baseline
  and+ duration = duration
  and+ rate = rate
  and+ send = send
  and+ response_channel = response_channel in
  run { file; baseline; duration; rate; send; response_channel }
```

In `and+ rate = rate`, the right-hand side refers to the outer
`int Term.t`. The left-hand name binds the parsed `int` in the body.
The named record keeps the rate in messages per second separate from
the two durations in seconds. The final expression still needs a
`~sleep` argument. Only the successful command evaluation path supplies
it inside Eio. Help and parse errors therefore need no MIDI session.

For two inputs, `let+ x = a and+ y = b in f x y` corresponds to
`Term.map (fun (x, y) -> f x y) (Term.product a b)`. OCaml supplies the
binding syntax. Cmdliner supplies the two operators. Independent terms
describe a fixed set of arguments. The operators schedule no fibers.

Jane Street's `let%map_open` expresses a similar composition through
`ppx_let`. It uses `Let_syntax.map` and `Let_syntax.both` and opens
`Let_syntax.Open_on_rhs` locally for each right-hand side. With Jane
Street Command that makes parameter constructors such as `flag`
available there. Cmdliner's `Term.Syntax` only brings the binding
operators into scope. Argument declarations still use `Arg`.
The application uses Cmdliner throughout.

## Measurement boundaries

`benchmark` creates virtual endpoints, warms each backend with probe zero
and reports 500 matching round trips in **microseconds**. It compares
the relay with native Thru. It does not exercise a USB device.

`stress` observes an existing route using two additional MIDI inputs.
It measures **milliseconds** using native packet timestamps converted to
a shared time origin. The selected edge must be the only edge whose
source never appears as a destination. Its destination must also resolve
to a readable return endpoint.

```mermaid
flowchart LR
    K[Controller source] --> R[Running router]
    R --> D[Hub destination]
    D -. Device .-> H[Hub source]
    H --> S[Downstream routes]
    K -->|Input timestamps| T[Stress monitor]
    H -->|Return timestamps| T
    T -. Optional CC 119 .-> D
```

The stress monitor does not create another controller-to-hub route.
Passive capture sends nothing. With `--send`, a successful baseline
permits the generator to send CC 119 on channel 16 directly to the hub.
The hub can forward it to every receiver. Check mappings, MIDI Learn,
Omni mode and downstream behavior before enabling that option.
The monitor does not generate scene commands.

For ordered input times x and return times y, the delay of pulse i is
`d[i] = y[i] - x[i]`. Added jitter is `abs(d[i] - d[i-1])`. This measures
the change in path delay, distinct from the controller's own clock jitter.

[Stress.analyze](../domain/stress.ml) uses the input interval from the
first to the last pulse to estimate the period. At 24 pulses per quarter
note the tempo is `2500 / period_ms`. Pairing requires strictly increasing
timestamps on both sides, equal pulse counts and delays in the range from
zero inclusive to half the mean period exclusive. At 180 BPM the cutoff
is about 6.94 ms. A rejected window signals ambiguous matching. The first
offending value alone cannot establish packet loss.

### Interpreting a hardware run

The [Eio hardware log](stress.md#eio-relay-on-hardware) records a
120-second run at 180.45 BPM with the two-domain dashboard.

| Observation | Result | Interpretation |
| --- | ---: | --- |
| Matched Clock | 8,662 / 8,662 | All selected input pulses paired |
| Test controls | 59,473 / 59,473 | Expected modulo sequence at 495.6 CC/s |
| Program changes | 40 / 40 | Channel 16 requests and channel 8 replies |
| Clock p99 during scenes | 0.9418 ms | Loaded window around the requests |
| Clock p99 after scenes | 0.9397 ms | CC traffic continued in the tail |
| PC response p99 | 2.7247 ms | Return to the Mac, excluding patch loading |

Program changes are paired by order and channel. The monitor does not
compare program numbers. The near-equal Clock percentiles describe this
run. They do not establish a worst-case bound or isolate a scheduler
effect. Compare equal durations, traffic, port topology and UI settings,
and retain rejected windows when reporting repeatability.

## Testing and maintenance

The [Alcotest suite](../test/test.ml) substitutes scripted events and
synthetic references for the native backend. A positive integer in the
command log records a connection attempt. A negative one records release.

```ocaml
let lifecycle () =
  let steps = ref [ Some 2; Some 2; None; Some 3 ] in
  let read p =
    let head = List.hd_exn !steps in
    steps := List.tl_exn !steps;
    resolve p [ "A", 1 ]
      (Option.value_map head ~default:[] ~f:(fun i -> [ "B", i ]))
  in
  expect (true, [ 2; -2; 3; -3 ], 0)
    (execute ~read [ Changed; Changed; Changed ])
```

The first scan acquires destination 2. An unchanged scan does nothing.
Disappearance releases 2. Reconnection acquires 3. The exhausted event
queue returns `Stop`, releasing 3. The expected log distinguishes an
unnecessary reconnect from a legitimate replacement.

| Change | Check before shipping |
| --- | --- |
| Parser or aliases | Missing or ambiguous names, cycles and fan-out |
| Router ownership | Rollback, failed release, reload and cancellation |
| Relay or packet layout | Fan-out, reconnects, order and callback lifetime |
| UI or scheduler | Compare plain, shared and isolated TUI runs |
| Timing analysis | Tied timestamps, boundaries, PC counts and CC wrap |

Run from the project root using the local switch.

```fish
make build
make test
make check CONFIG=config/routes.example.json
make doc
```

The first three checks do not start a live router. The documentation
build compiles separate copies of the CLI and test modules for odoc.
It does not execute them. The generator in [docs/site.ml](site.ml)
assembles the offline index and HTML source views.

## Native run loop

The [virtual-port prototype](../experiments/runloop/README.md) tests the
native notification bridge and cancellation separately from the router.
It includes a polling control and measurements for both modes.

With interactive `make run`, the first MIDI client belongs to a dedicated
domain running CFRunLoop. The router opens a second client after the
observer is ready. Both modes use the same snapshot and command logic.

```mermaid
flowchart TB
    Native[Native topology notification] --> Bridge[Run-loop compatible wake-up]
    Keys[Keyboard commands] --> Events[Coalesced control events]
    Signals[Signal flags] --> Events
    Bridge --> Events
    Retry[One-second maintenance tick] --> Events
    Events --> Wait[Wait for next decision]
    Wait --> Owner[Single routing fiber]
    Owner --> Table[Published feed map]
    Table --> Callback[Existing MIDI read callback]
```

The native callback releases a semaphore once per pending batch.
A daemon fiber consumes the token and sets the topology flag. Signals
and keyboard actions set control flags. An Eio condition wakes the
single writer, which checks stop, reload, topology and maintenance in
that order. The one-second tick drains plain-mode errors and allows
failed reconciliation to retry. Healthy idle ticks skip enumeration.

The dedicated observer adds a fourth domain to the default interactive
session. The terminal has its own scheduler. The packet callback path is unchanged.
Shutdown disposes the relay client before signalling and waking the
native loop and joining the observer domain.

The [four-domain hardware test](stress.md#four-domain-hardware-load-test)
recorded 8,662 matched Clock pulses under CC and scene load. Physical
hotplug and idle CPU use still need comparison against the polling fallback.
