open Base
open Patch_domain
open Cmdliner

let config =
  Arg.(
    value
    & opt string "config/routes.json"
    & info [ "c"; "config" ] ~docv:"FILE" ~doc:"Path to the JSON configuration file.")

let command name doc term = Cmd.v (Cmd.info name ~doc) term

let plain =
  Arg.(value & flag & info [ "plain" ] ~doc:"Disable the interactive MIDI monitor.")

let execute f file () =
  let open Lwt_result.Infix in
  Lwt_result.lift (App.load file) >>= f file

let configured name doc f = command name doc Term.(const (execute f) $ config)

let main =
  let commands =
    [ Stress_test.command config
    ; command
        "benchmark"
        "Compare Thru and OCaml callback latency on virtual ports."
        Term.(const Benchmark.run)
    ; command "devices" "List CoreMIDI ports." Term.(const App.devices)
    ; configured "check" "Validate the configuration offline." (fun _ plan ->
        Stdio.printf "Маршрутов: %d\n" (List.length (Plan.edges plan));
        Lwt_result.return ())
    ; configured "routes" "Check route availability." (fun _ -> App.routes)
    ; command
        "start"
        "Start routing. Send SIGHUP to reload or SIGINT or SIGTERM to stop."
        Term.(const (fun plain -> execute (App.start ~plain)) $ plain $ config)
    ]
  in
  Cmd.group (Cmd.info "midipatch" ~doc:"CoreMIDI routing") commands

let () =
  let execute run =
    Or_error.try_with_join (fun () -> Lwt_main.run (run ()))
    |> Stdlib.Result.fold
         ~ok:(fun () -> Cmd.Exit.ok)
         ~error:(fun e ->
           Stdio.eprintf "midipatch: %s\n%!" (Error.to_string_hum e);
           Cmd.Exit.some_error)
  in
  Cmd.eval_value main
  |> Stdlib.Result.fold
       ~ok:(function
         | `Ok run -> execute run
         | `Help | `Version -> Cmd.Exit.ok)
       ~error:(function
         | `Parse | `Term -> Cmd.Exit.cli_error
         | `Exn -> Cmd.Exit.internal_error)
  |> Stdlib.exit
