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
    Lwt.return
      (Midi.ports client
       >>| fun ports ->
       let show kind ports =
         List.iter ports ~f:(fun (name, _) -> Stdio.printf "%s  %s\n" kind name)
       in
       show "IN " ports.sources;
       show "OUT" ports.destinations))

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
  Midi.with_client (fun client ->
    Lwt.return (Or_error.map (snapshot client plan) ~f:report))

let warn e = Stdio.eprintf "Ошибка маршрутизации: %s\n%!" (Error.to_string_hum e)

let rec next_event client ~reload ~poll file remaining =
  let open Lwt.Infix in
  Lwt_unix.sleep 0.1
  >>= fun () ->
  let changed = Midi.changed client in
  if !reload
  then (
    reload := false;
    Lwt.return (Router.Reload (load file)))
  else if changed
  then Lwt.return Router.Changed
  else if remaining = 1
  then (
    poll ();
    Lwt.return Router.Idle)
  else next_event client ~reload ~poll file (remaining - 1)

let serve client ~commands ~dashboard ~poll file initial =
  let stop, wake = Lwt.wait ()
  and reload = ref false in
  let quit _ = if Lwt.is_sleeping stop then Lwt.wakeup_later wake () in
  let signals =
    Lwt_unix.on_signal Stdlib.Sys.sighup (fun _ -> reload := true)
    :: List.map [ Stdlib.Sys.sigint; Stdlib.Sys.sigterm ] ~f:(fun s ->
      Lwt_unix.on_signal s quit)
  in
  let wait () =
    let open Lwt.Infix in
    Lwt.pick
      [ (Lwt.protected stop >|= fun () -> Router.Stop)
      ; next_event client ~reload ~poll file 10
      ]
  in
  let run ~report ~warn =
    Router.serve ~snapshot:(snapshot client) ~commands ~initial ~wait ~report ~warn
  in
  let start () =
    match dashboard with
    | None -> run ~report ~warn
    | Some relay ->
      Dashboard.start
        relay
        ~quit:(fun () -> quit 0)
        ~reload:(fun () -> reload := true)
        run
  in
  Lwt.finalize start (fun () ->
    List.iter signals ~f:Lwt_unix.disable_signal_handler;
    Lwt.return_unit)

let system_thru client =
  let commands =
    Router.{ connect = Midi.connect client; disconnect = Midi.disconnect client }
  in
  serve client ~commands ~dashboard:None ~poll:Fn.ignore

let forward client ~plain file initial =
  let monitor = not plain in
  let open Lwt_result.Infix in
  Lwt_result.lift (Midi.relay client ~monitor)
  >>= fun relay ->
  let commands =
    Router.{ connect = Midi.forward relay; disconnect = Midi.remove relay }
  in
  let dashboard = Option.some_if monitor relay in
  let poll () = if not monitor then Result.iter_error (Midi.drain relay) ~f:warn in
  serve client ~commands ~dashboard ~poll file initial

let start ~plain ~thru file initial =
  Midi.with_watcher (fun client ->
    let run = if thru then system_thru client else forward client ~plain in
    run file initial)
