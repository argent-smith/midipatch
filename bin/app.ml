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

let start ~plain file initial =
  Midi.with_client (fun client ->
    let commands =
      Router.{ connect = Midi.connect client; disconnect = Midi.disconnect client }
    in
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
        ; (Lwt_unix.sleep 1.
           >|= fun () ->
           if !reload
           then (
             reload := false;
             Router.Reload (load file))
           else Router.Tick)
        ]
    in
    let warn e = Stdio.eprintf "Ошибка маршрутизации: %s\n%!" (Error.to_string_hum e) in
    Lwt.finalize
      (fun () ->
         let run ~report ~warn =
           Router.serve ~snapshot:(snapshot client) ~commands ~initial ~wait ~report ~warn
         in
         if plain || not (Dashboard.available ())
         then run ~report ~warn
         else
           Dashboard.start
             client
             ~quit:(fun () -> quit 0)
             ~reload:(fun () -> reload := true)
             run)
      (fun () ->
         List.iter signals ~f:Lwt_unix.disable_signal_handler;
         Lwt.return_unit))
