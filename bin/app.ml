open Base
open Patch_domain
open Midipatch
module Midi = Core_midi.Client

let load file =
  let open Or_error.Monad_infix in
  Or_error.try_with (fun () -> Yojson.Safe.from_file file) >>= Config.parse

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

let snapshot client plan =
  let open Or_error.Monad_infix in
  Midi.ports client
  >>= fun { sources; destinations } -> Plan.resolve plan ~sources ~destinations

let report routes =
  List.iter routes ~f:(fun ((e : Plan.edge), state) ->
    let label =
      match state with
      | Route.Ready _ -> "доступен"
      | Missing_source -> "нет источника"
      | Missing_destination -> "нет получателя"
      | Missing_both -> "нет обоих портов"
    in
    Stdio.printf "%s → %s [%s]\n%!" e.source e.destination label)

let routes plan =
  Midi.with_client (fun client -> Or_error.map (snapshot client plan) ~f:report)

let warn e = Stdio.eprintf "Ошибка маршрутизации: %s\n%!" (Error.to_string_hum e)

let listen sw signal notify =
  let previous = Stdlib.Sys.signal signal (Signal_handle (fun _ -> notify ())) in
  Eio.Switch.on_release sw (fun () -> Stdlib.Sys.set_signal signal previous)

let controls sw =
  let stopped = Atomic.make false
  and pending = Atomic.make false in
  let quit () = Atomic.set stopped true
  and reload () = Atomic.set pending true in
  listen sw Stdlib.Sys.sigint quit;
  listen sw Stdlib.Sys.sigterm quit;
  listen sw Stdlib.Sys.sighup reload;
  quit, reload, stopped, pending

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

let serve client ~sleep ~commands ~dashboard ~poll file initial =
  Eio.Switch.run (fun sw ->
    let quit, reload, stopped, pending = controls sw in
    let wait () = next_event client ~sleep ~stopped ~pending ~poll file 10 in
    let run ~report ~warn =
      Router.serve ~snapshot:(snapshot client) ~commands ~initial ~wait ~report ~warn
    in
    match dashboard with
    | None -> run ~report ~warn
    | Some relay -> Dashboard.start relay ~sleep ~quit ~reload run)

let system_thru client ~sleep =
  let commands =
    Router.{ connect = Midi.connect client; disconnect = Midi.disconnect client }
  in
  serve client ~sleep ~commands ~dashboard:None ~poll:Fn.ignore

let forward client ~plain ~sleep file initial =
  let monitor = not plain in
  let open Or_error.Monad_infix in
  Midi.relay client ~monitor
  >>= fun relay ->
  let commands =
    Router.{ connect = Midi.forward relay; disconnect = Midi.remove relay }
  in
  let dashboard = Option.some_if monitor relay in
  let poll () = if not monitor then Result.iter_error (Midi.drain relay) ~f:warn in
  serve client ~sleep ~commands ~dashboard ~poll file initial

let start ~plain ~thru ~sleep file initial =
  Midi.with_watcher (fun client ->
    let run = if thru then system_thru client else forward client ~plain in
    run ~sleep file initial)
