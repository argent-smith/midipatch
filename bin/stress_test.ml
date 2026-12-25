open Base
open Patch_domain
open Cmdliner
module Traffic = Core_midi.Traffic

let show label (s : Statistics.t) =
  Stdio.printf
    "%s, мс: p50 %.4f  p95 %.4f  p99 %.4f  max %.4f\n%!"
    label
    s.p50
    s.p95
    s.p99
    s.maximum

let report label ~start ~stop input output =
  let open Or_error.Monad_infix in
  Stress.analyze ~start ~stop input output
  >>| fun r ->
  Stdio.printf "%s: %.2f BPM, Clock %d/%d\n" label r.bpm r.pulses r.pulses;
  show "Задержка" r.latency;
  show "Добавленный джиттер" r.jitter

let generate monitor send ~rate ~start ~stop =
  let open Lwt.Infix in
  let period = 1000. /. Float.of_int rate in
  let rec loop i next =
    let t = Traffic.now monitor in
    if Float.(t >= stop)
    then Lwt.return i
    else if Float.(t < next)
    then Lwt_unix.sleep ((Float.min stop next -. t) /. 1000.) >>= fun () -> loop i next
    else (
      send i;
      loop (i + 1) (Float.max (next +. period) (t +. (period /. 4.))))
  in
  loop 0 start

let inspect monitor ~start ~stop ~sent ~response_channel =
  let open Or_error.Monad_infix in
  Traffic.read monitor
  >>= fun (source, hub) ->
  let input = Stress.clocks source
  and output = Stress.clocks hub in
  let pcs =
    Stress.programs ~channel:16 source
    |> List.filter ~f:(fun t -> Float.(t >= start && t < stop))
  in
  Stdio.printf "PC на канале 16: %d\n%!" (List.length pcs);
  let full = report "Замер" ~start ~stop input output in
  let scenes =
    if List.length pcs < 2
    then Ok ()
    else
      report
        "Серия PC"
        ~start:(Float.max start (List.hd_exn pcs -. 100.))
        ~stop:(Float.min stop (List.last_exn pcs +. 200.))
        input
        output
  in
  let replies =
    Option.value_map response_channel ~default:(Ok ()) ~f:(fun channel ->
      if List.is_empty pcs
      then Or_error.error_string "Нет запросов PC на канале 16"
      else
        Stress.programs ~channel hub
        |> List.filter ~f:(fun t -> Float.(t >= start))
        |> Stress.responses pcs
        >>| show "Ответ PC")
  in
  let tail =
    Option.value_map (List.last pcs) ~default:(Ok ()) ~f:(fun last ->
      if Float.(stop -. last < 3000.)
      then Ok ()
      else report "После серии PC" ~start:(last +. 500.) ~stop:(stop -. 100.) input output)
  in
  let controls =
    Option.value_map sent ~default:(Ok ()) ~f:(fun sent ->
      let received =
        List.filter hub ~f:(fun (s : Stress.sample) -> Float.(s.at >= start))
      in
      Stress.check_controls ~sent received
      >>| fun () ->
      Stdio.printf
        "CC 119: %d/%d, %.1f CC/с, порядок сохранён\n%!"
        sent
        sent
        (Float.of_int sent *. 1000. /. (stop -. start)))
  in
  Or_error.combine_errors_unit [ full; scenes; tail; replies; controls ]

let run file baseline duration rate send response_channel () =
  let open Lwt_result.Infix in
  Lwt_result.lift
    (let open Or_error.Monad_infix in
     (if Option.exists response_channel ~f:(fun n -> n < 1 || n > 16)
      then Or_error.error_string "response-channel: 1–16"
      else Stress.validate ~baseline ~duration ~rate)
     >>= fun () -> App.load file >>= Stress.route)
  >>= fun (edge : Plan.edge) ->
  Stdio.printf
    "%s → %s. Фоновый замер %d с, не переключайте сцены.\n%!"
    edge.source
    edge.destination
    baseline;
  Traffic.with_monitor edge (fun monitor ->
    let sleep seconds = Lwt_result.ok (Lwt_unix.sleep seconds) in
    let before = Traffic.now monitor in
    sleep (Float.of_int baseline)
    >>= fun () ->
    let until = Traffic.now monitor in
    sleep 0.1
    >>= fun () ->
    Lwt_result.lift (Traffic.read monitor)
    >>= fun (source, hub) ->
    Lwt_result.lift
      (report "Фон" ~start:before ~stop:until (Stress.clocks source) (Stress.clocks hub))
    >>= fun () ->
    Lwt_result.lift
      (if send then Or_error.map (Traffic.sender monitor) ~f:Option.some else Ok None)
    >>= fun sender ->
    Stdio.printf
      "%s. Замер %d с. Переключайте сцены сейчас.\n%!"
      (if send then "CC 119, канал 16" else "Без отправки CC")
      duration;
    let start = Traffic.now monitor in
    let stop = start +. (Float.of_int duration *. 1000.) in
    let measure = function
      | None -> sleep (Float.of_int duration) >|= fun () -> None
      | Some emit ->
        Lwt_result.ok (generate monitor emit ~rate ~start ~stop) >|= Option.some
    in
    measure sender
    >>= fun sent ->
    sleep 0.15
    >>= fun () -> Lwt_result.lift (inspect monitor ~start ~stop ~sent ~response_channel))

let command config =
  let integer name default doc =
    Arg.(value & opt int default & info [ name ] ~docv:"N" ~doc)
  in
  let baseline = integer "baseline" 12 "Baseline seconds (1–60)." in
  let duration = integer "duration" 60 "Measurement seconds (1–300)." in
  let rate = integer "rate" 500 "Target CC messages per second (1–1000)." in
  let response_channel =
    Arg.(
      value
      & opt (some int) None
      & info
          [ "response-channel" ]
          ~docv:"CH"
          ~doc:
            "Expect one returning PC on CH (1–16) per channel 16 PC and report its \
             latency.")
  in
  let send =
    Arg.(
      value
      & flag
      & info
          [ "send" ]
          ~doc:
            "Send real CC 119 on channel 16 to the hub. Check downstream devices first.")
  in
  Cmd.v
    (Cmd.info
       "stress"
       ~doc:
         "Measure live Clock latency and jitter on an existing route. Passive unless \
          --send is set.")
    Term.(const run $ config $ baseline $ duration $ rate $ send $ response_channel)
