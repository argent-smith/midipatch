(** Parse commands before starting Eio so help and syntax errors do not acquire MIDI
    resources. *)

open Base
open Patch_domain
open Cmdliner

(** Share the same configuration path option between validation, routing and
    measurement. *)
let config =
  Arg.(
    value
    & opt string "config/routes.json"
    & info [ "c"; "config" ] ~docv:"FILE" ~doc:"Path to the JSON configuration file.")

(** [Main] runs the job on the initial domain. [Separate] moves the entire
    interactive session to a managed domain. *)
type execution =
  | Main (** Run on the initial Eio domain. *)
  | Separate (** Create a managed domain for the interactive session. *)

(** Pair ordinary commands with their default execution policy without running them
    during argument parsing. *)
let command name doc term =
  Cmd.v (Cmd.info name ~doc) (Term.map (fun run -> Main, fun ~mgr:_ -> run) term)

(** Disable interactive monitoring even on a terminal. *)
let plain =
  Arg.(value & flag & info [ "plain" ] ~doc:"Disable the interactive MIDI monitor.")

(** Provide a comparison mode in which rendering and foreign callbacks share the
    initial domain. *)
let single_domain =
  Arg.(
    value
    & flag
    & info
        [ "single-domain" ]
        ~doc:
          "Run the dashboard and MIDI callbacks on the same OCaml domain for comparison.")

(** Select the legacy system routing backend and text output. *)
let thru =
  Arg.(
    value
    & flag
    & info
        [ "system-thru" ]
        ~doc:
          "Use legacy CoreMIDI Thru with plain logs. Avoid on systems experiencing \
           MIDIServer crashes.")

(** Load the plan once for initial startup and retain its path for subsequent
    reloads. *)
let execute f file ~sleep =
  let open Or_error.Monad_infix in
  App.load file >>= f ~sleep file

(** Lift a plan-consuming operation into a command with the common configuration
    argument. *)
let configured name doc f =
  let open Term.Syntax in
  command
    name
    doc
    (let+ file = config in
     execute f file)

(** Choose the execution mode before creating the watcher. Keep client creation and
    notification delivery on the same thread. *)
let runloop =
  Arg.(
    value
    & vflag
        None
        [ ( Some true
          , info
              [ "runloop" ]
              ~doc:
                "Use a dedicated notification domain (default for the multi-domain \
                 dashboard)." )
        ; ( Some false
          , info
              [ "no-runloop" ]
              ~doc:"Pump CoreMIDI notifications on the router domain every 100 ms." )
        ])

let start =
  let open Term.Syntax in
  let+ file = config
  and+ diagnostics =
    Arg.(
      value
      & flag
      & info [ "diagnostics" ] ~doc:"Trace runtime phases and routing fiber wake-up lag.")
  and+ runloop = runloop
  and+ plain = plain
  and+ thru = thru
  and+ single_domain = single_domain in
  let interactive = (not (plain || thru)) && Dashboard.available () in
  let separate = interactive && not single_domain in
  let mode = if separate then Separate else Main in
  let runloop = Option.value runloop ~default:separate in
  let run ~mgr ~sleep =
    let start ~sleep file initial =
      let route watch =
        App.start
          ~ui_mgr:(Option.some_if (not single_domain) mgr)
          ~watch
          ~plain:(not interactive)
          ~thru
          ~sleep
          file
          initial
      in
      Diagnostics.with_probe ~sleep diagnostics (fun () ->
        if runloop
        then Core_midi.Bridge.with_watcher mgr (fun await -> route (Some await))
        else route None)
    in
    execute start file ~sleep
  in
  mode, run

(** The command group returns a deferred job together with its domain policy. *)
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
        start
    ]
  in
  Cmd.group (Cmd.info "midipatch" ~doc:"CoreMIDI routing") commands

(** Foreign read callbacks enter OCaml on domain zero. Supply a monotonic sleep
    function to the job and join any managed domain before returning its result. *)
let launch (mode, run) =
  Eio_main.run (fun env ->
    let sleep = Eio.Time.Mono.sleep (Eio.Stdenv.mono_clock env) in
    let run = run ~mgr:(Eio.Stdenv.domain_mgr env) in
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
