(** Wire the command-line modes to a scoped client and a single routing loop. *)

open Base
open Patch_domain
open Midipatch
module Midi = Core_midi.Client

let load file =
  let open Or_error.Monad_infix in
  Or_error.try_with (fun () -> Yojson.Safe.from_file file)
  |> Result.map_error ~f:(fun err ->
    Error.of_string
      (Locale.(render read_error) ~file ~reason:(Error.to_string_hum err) ()))
  >>= Config.parse

let devices () =
  Midi.with_client (fun client ->
    let open Or_error.Monad_infix in
    Midi.ports client
    >>| fun ports ->
    let show kind ports =
      List.iter ports ~f:(fun (name, _) -> Stdio.printf "%s  %s\n" kind name)
    in
    show "IN " ports.sources;
    show "OUT" ports.destinations)

(* Resolve against one complete enumeration before issuing any connection command. *)
let snapshot client plan =
  let open Or_error.Monad_infix in
  Midi.ports client
  >>= fun { sources; destinations } -> Plan.resolve plan ~sources ~destinations

let report routes =
  List.iter routes ~f:(fun ((e : Plan.edge), state) ->
    let label =
      match state with
      | Route.Ready _ -> Locale.(get available)
      | Missing_source -> Locale.(get missing_source)
      | Missing_destination -> Locale.(get missing_destination)
      | Missing_both -> Locale.(get missing_both)
    in
    Stdio.printf "%s → %s [%s]\n%!" e.source e.destination label)

let routes plan =
  Midi.with_client (fun client -> Or_error.map (snapshot client plan) ~f:report)

let warn e =
  Stdio.eprintf
    "%s\n%!"
    (Locale.(render routing_error) ~reason:(Error.to_string_hum e) ())

(* Restore the previous handler on switch release, including exceptional exit. *)
let listen sw signal notify =
  let previous = Stdlib.Sys.signal signal (Signal_handle (fun _ -> notify ())) in
  Eio.Switch.on_release sw (fun () -> Stdlib.Sys.set_signal signal previous)

(* Signals and keyboard actions set the same flags. Keep I/O and suspension out
   of the signal handlers. Repeated reload requests coalesce. *)
let controls sw wake =
  let stopped = Atomic.make false
  and pending = Atomic.make false in
  let quit () =
    Atomic.set stopped true;
    wake ()
  and reload () =
    Atomic.set pending true;
    wake ()
  in
  listen sw Stdlib.Sys.sigint quit;
  listen sw Stdlib.Sys.sigterm quit;
  listen sw Stdlib.Sys.sighup reload;
  quit, reload, stopped, pending

(* Run the Core Foundation pump on the client thread. Stop takes priority over reload
   and topology changes. Ten quiet ticks yield an idle retry opportunity without
   enumerating ports. *)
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

(* Register the waiter before testing flags. A signal arriving during
   the test therefore cannot be lost. Idle ticks are for recovery and
   relay diagnostics only and never pump Core Foundation. *)
let event_wait sw ~sleep ~wake ~stopped ~pending ~poll file await =
  let changed = Atomic.make false
  and idle = Atomic.make false in
  let rec publish flag wait () =
    wait ();
    Atomic.set flag true;
    Eio.Condition.broadcast wake;
    publish flag wait ()
  in
  Eio.Fiber.fork_daemon ~sw (publish changed await);
  Eio.Fiber.fork_daemon ~sw (publish idle (fun () -> sleep 1.));
  let next () =
    if Atomic.get stopped
    then Some Router.Stop
    else if Atomic.exchange pending false
    then Some (Router.Reload (load file))
    else if Atomic.exchange changed false
    then Some Router.Changed
    else if Atomic.exchange idle false
    then (
      poll ();
      Some Router.Idle)
    else None
  in
  fun () -> Eio.Condition.loop_no_mutex wake next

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

let system_thru ~watch client ~sleep =
  let commands =
    Router.{ connect = Midi.connect client; disconnect = Midi.disconnect client }
  in
  serve ~ui_mgr:None ~watch client ~sleep ~commands ~dashboard:None ~poll:Fn.ignore

(* Only one consumer drains a relay. In plain mode the idle hook checks for send
   failures. The router samples monitored activity for an interactive session. *)
let forward ~ui_mgr ~watch client ~plain ~sleep file initial =
  let monitor = not plain in
  let open Or_error.Monad_infix in
  Midi.relay client ~monitor
  >>= fun relay ->
  let commands =
    Router.{ connect = Midi.forward relay; disconnect = Midi.remove relay }
  in
  let dashboard = Option.some_if monitor relay in
  let poll () = if not monitor then Result.iter_error (Midi.drain relay) ~f:warn in
  serve ~ui_mgr ~watch client ~sleep ~commands ~dashboard ~poll file initial

let start ~ui_mgr ~watch ~plain ~thru ~sleep file initial =
  let with_client =
    if Option.is_some watch then Midi.with_client else Midi.with_watcher
  in
  with_client (fun client ->
    let run =
      if thru then system_thru ~watch client else forward ~ui_mgr ~watch client ~plain
    in
    run ~sleep file initial)
