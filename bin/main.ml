(** Parse commands before starting Eio so help and syntax errors do not acquire MIDI
    resources. *)

open Base
open Patch_domain
open Cmdliner

(** Resolve the per-user default once so reloads use the same path.
    A process launched without HOME can still use the account directory. *)
let default_config =
  let home =
    match Stdlib.Sys.getenv_opt "HOME" with
    | Some path when not (Stdlib.Filename.is_relative path) -> path
    | _ -> (Unix.getpwuid (Unix.getuid ())).pw_dir
  in
  Stdlib.Filename.concat home ".config/midipatch/routes.json"

(** Share the same configuration path option between validation, routing and
    measurement. *)
let config =
  Arg.(
    value
    & opt string default_config
    & info [ "c"; "config" ] ~docv:Locale.(get file_arg) ~doc:Locale.(get config_help))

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
let plain = Arg.(value & flag & info [ "plain" ] ~doc:Locale.(get plain_help))

(** Provide a comparison mode in which rendering and foreign callbacks share the
    initial domain. *)
let single_domain =
  Arg.(value & flag & info [ "single-domain" ] ~doc:Locale.(get single_help))

(** Select the legacy system routing backend and text output. *)
let thru = Arg.(value & flag & info [ "system-thru" ] ~doc:Locale.(get thru_help))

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
        [ Some true, info [ "runloop" ] ~doc:Locale.(get observer_help)
        ; Some false, info [ "no-runloop" ] ~doc:Locale.(get poll_help)
        ])

let start =
  let open Term.Syntax in
  let+ file = config
  and+ diagnostics =
    Arg.(value & flag & info [ "diagnostics" ] ~doc:Locale.(get diagnostics_help))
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
    [ command "stress" Locale.(get stress_help) (Stress_test.term config)
    ; command "benchmark" Locale.(get benchmark_help) Term.(const Benchmark.run)
    ; command
        "devices"
        Locale.(get devices_help)
        Term.(const (fun ~sleep:_ -> App.devices ()))
    ; configured
        "check"
        Locale.(get check_help)
        (fun ~sleep:_ _ plan ->
           Stdio.printf
             "%s\n%!"
             (Locale.(render route_count) ~count:(List.length (Plan.edges plan)) ());
           Ok ())
    ; configured "routes" Locale.(get routes_help) (fun ~sleep:_ _ -> App.routes)
    ; Cmd.v (Cmd.info "start" ~doc:Locale.(get start_help)) start
    ]
  in
  Cmd.group (Cmd.info "midipatch" ~doc:Locale.(get summary)) commands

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
