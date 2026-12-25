open Base
open Patch_domain
open Cmdliner

let config =
  Arg.(
    value
    & opt string "config/routes.json"
    & info [ "c"; "config" ] ~docv:"FILE" ~doc:"Путь к конфигурации JSON.")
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
        "Сравнить задержку Thru и обработчика OCaml на временных портах."
        Term.(const Benchmark.run)
    ; command "devices" "Показать порты CoreMIDI." Term.(const App.devices)
    ; configured "check" "Проверить конфигурацию без подключения." (fun _ plan ->
        Stdio.printf "Маршрутов: %d\n" (List.length (Plan.edges plan));
        Lwt_result.return ())
    ; configured "routes" "Проверить доступность маршрутов." (fun _ -> App.routes)
    ; configured
        "start"
        "Запустить маршрутизацию. SIGHUP перечитывает файл, SIGINT и SIGTERM завершают \
         процесс."
        App.start
    ]
  in
  Cmd.group (Cmd.info "midipatch" ~doc:"Маршрутизация CoreMIDI") commands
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
