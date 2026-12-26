open Base
open Patch_domain
open Cmdliner

let config =
  Arg.(
    value
    & opt string "config/routes.json"
    & info [ "c"; "config" ] ~docv:"FILE" ~doc:"Path to the JSON configuration file.")

type execution =
  | Main
  | Separate

let command name doc term =
  Cmd.v (Cmd.info name ~doc) (Term.map (fun run -> Main, run) term)

let plain =
  Arg.(value & flag & info [ "plain" ] ~doc:"Disable the interactive MIDI monitor.")

let single_domain =
  Arg.(
    value
    & flag
    & info
        [ "single-domain" ]
        ~doc:
          "Run the dashboard and MIDI callbacks on the same OCaml domain for comparison.")

let thru =
  Arg.(
    value
    & flag
    & info
        [ "system-thru" ]
        ~doc:
          "Use legacy CoreMIDI Thru with plain logs. Avoid on systems experiencing \
           MIDIServer crashes.")

let execute f file ~sleep =
  let open Or_error.Monad_infix in
  App.load file >>= f ~sleep file

let configured name doc f = command name doc Term.(const (execute f) $ config)

let start plain thru single_domain file =
  let interactive = (not (plain || thru)) && Dashboard.available () in
  let mode = if interactive && not single_domain then Separate else Main in
  mode, execute (App.start ~plain:(not interactive) ~thru) file

let main =
  let commands =
    [ command
        "stress"
        "Measure live Clock latency and jitter on an existing route. Passive unless \
         --send is set."
        (Stress_test.term config)
    ; command
        "benchmark"
        "Compare Thru and OCaml callback latency on virtual ports."
        Term.(const Benchmark.run)
    ; command
        "devices"
        "List CoreMIDI ports."
        Term.(const (fun ~sleep:_ -> App.devices ()))
    ; configured "check" "Validate the configuration offline." (fun ~sleep:_ _ plan ->
        Stdio.printf "Маршрутов: %d\n" (List.length (Plan.edges plan));
        Ok ())
    ; configured "routes" "Check route availability." (fun ~sleep:_ _ -> App.routes)
    ; Cmd.v
        (Cmd.info
           "start"
           ~doc:"Start routing. Send SIGHUP to reload or SIGINT or SIGTERM to stop.")
        Term.(const start $ plain $ thru $ single_domain $ config)
    ]
  in
  Cmd.group (Cmd.info "midipatch" ~doc:"CoreMIDI routing") commands

(* Foreign CoreMIDI callbacks enter OCaml on domain zero. *)
let launch (mode, run) =
  Eio_main.run (fun env ->
    let sleep = Eio.Time.Mono.sleep (Eio.Stdenv.mono_clock env) in
    match mode with
    | Main -> run ~sleep
    | Separate ->
      Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () -> run ~sleep))

let () =
  let execute job =
    Or_error.try_with_join (fun () -> launch job)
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
