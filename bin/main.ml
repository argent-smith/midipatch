open Base
open Patch_domain
open Cmdliner

let config =
  Arg.(
    value
    & opt string "config/routes.json"
    & info [ "c"; "config" ] ~docv:"FILE" ~doc:"Path to the JSON configuration file.")
;;

let command name doc term = Cmd.v (Cmd.info name ~doc) term

let configured name doc f =
  let execute file () =
    let open Lwt_result.Infix in
    Lwt.return (App.load file) >>= f file
  in
  command name doc Term.(const execute $ config)
;;

let main =
  let commands =
    [ command
        "benchmark"
        "Compare Thru and OCaml callback latency on virtual ports."
        Term.(const Benchmark.run)
    ; command "devices" "List CoreMIDI ports." Term.(const App.devices)
    ; configured "check" "Validate the configuration offline." (fun _ plan ->
        Stdio.printf "Маршрутов: %d\n" (List.length (Plan.edges plan));
        Lwt_result.return ())
    ; configured "routes" "Check route availability." (fun _ -> App.routes)
    ; configured
        "start"
        "Start routing. Send SIGHUP to reload or SIGINT or SIGTERM to stop."
        App.start
    ]
  in
  Cmd.group (Cmd.info "midipatch" ~doc:"CoreMIDI routing") commands
;;

let () =
  let code =
    match Cmd.eval_value main with
    | Ok (`Ok run) ->
      (match Or_error.join (Or_error.try_with (fun () -> Lwt_main.run (run ()))) with
       | Ok () -> Cmd.Exit.ok
       | Error e ->
         Stdio.eprintf "midipatch: %s\n%!" (Error.to_string_hum e);
         Cmd.Exit.some_error)
    | Ok (`Help | `Version) -> Cmd.Exit.ok
    | Error (`Parse | `Term) -> Cmd.Exit.cli_error
    | Error `Exn -> Cmd.Exit.internal_error
  in
  Stdlib.exit code
;;
