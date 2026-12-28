(** Coordinate passive Clock capture, optional live CC traffic and post-run analysis. *)

open Base
open Patch_domain
open Cmdliner
module Traffic = Core_midi.Traffic

let show label (s : Statistics.t) =
  Stdio.printf
    "%s\n%!"
    (Locale.(render percentiles)
       ~label
       ~median:s.p50
       ~p95:s.p95
       ~p99:s.p99
       ~maximum:s.maximum
       ())

let report trace label ~start ~stop input output =
  let open Or_error.Monad_infix in
  Stress.observe ~start ~stop input output
  >>= fun window ->
  let r = window.stats in
  if window.ambiguous > 0
  then Stdio.printf "%s\n%!" (Locale.(render tentative) ~count:window.ambiguous ());
  Stdio.printf
    "%s\n%!"
    (Locale.(render clock_report) ~label ~bpm:r.bpm ~received:r.pulses ~sent:r.pulses ());
  show Locale.(get latency) r.latency;
  show Locale.(get jitter) r.jitter;
  Option.iter trace ~f:(fun t -> Diagnostics.report t ~start ~stop window.pairs);
  window.validation

(* Schedule against the capture clock in milliseconds. If a wake-up is late, allow
   partial catch-up but leave at least a quarter period after the last send
   timestamp. Return the actual count. *)
let generate ~sleep monitor send ~rate ~start ~stop =
  let period = 1000. /. Float.of_int rate in
  let rec loop i next =
    let t = Traffic.now monitor in
    if Float.(t >= stop)
    then i
    else if Float.(t < next)
    then (
      sleep ((Float.min stop next -. t) /. 1000.);
      loop i next)
    else (
      send i;
      loop (i + 1) (Float.max (next +. period) (t +. (period /. 4.))))
  in
  loop 0 start

(* Compute the full window and optional scene windows independently. Keep the tail
   separate to expose timing after the last request while CC generation is still
   active. *)
let inspect trace monitor ~start ~stop ~sent ~response_channel =
  let open Or_error.Monad_infix in
  Traffic.read monitor
  >>= fun (source, hub) ->
  let input = Stress.clocks source
  and output = Stress.clocks hub in
  let pcs =
    Stress.programs ~channel:16 source
    |> List.filter ~f:(fun t -> Float.(t >= start && t < stop))
  in
  Stdio.printf "%s\n%!" (Locale.(render pc_count) ~count:(List.length pcs) ());
  let full = report trace Locale.(get measurement) ~start ~stop input output in
  let scenes =
    if List.length pcs < 2
    then Ok ()
    else
      report
        trace
        Locale.(get pc_burst)
        ~start:(Float.max start (List.hd_exn pcs -. 100.))
        ~stop:(Float.min stop (List.last_exn pcs +. 200.))
        input
        output
  in
  let replies =
    Option.value_map response_channel ~default:(Ok ()) ~f:(fun channel ->
      if List.is_empty pcs
      then Or_error.error_string Locale.(get no_pc)
      else
        Stress.programs ~channel hub
        |> List.filter ~f:(fun t -> Float.(t >= start))
        |> Stress.responses pcs
        >>| show Locale.(get pc_reply))
  in
  let tail =
    Option.value_map (List.last pcs) ~default:(Ok ()) ~f:(fun last ->
      if Float.(stop -. last < 3000.)
      then Ok ()
      else
        report
          trace
          Locale.(get after_pc)
          ~start:(last +. 500.)
          ~stop:(stop -. 100.)
          input
          output)
  in
  let controls =
    Option.value_map sent ~default:(Ok ()) ~f:(fun sent ->
      let received =
        List.filter hub ~f:(fun (s : Stress.sample) -> Float.(s.at >= start))
      in
      Stress.check_controls ~sent received
      >>| fun () ->
      Stdio.printf
        "%s\n%!"
        (Locale.(render cc_report)
           ~received:sent
           ~sent
           ~rate:(Float.of_int sent *. 1000. /. (stop -. start))
           ()))
  in
  Or_error.combine_errors_unit [ full; scenes; tail; replies; controls ]

(* Wait briefly after the baseline boundary for in-flight replies. Timestamps
   determine membership in the measured interval. *)
let background trace ~sleep monitor seconds =
  let open Or_error.Monad_infix in
  let start = Traffic.now monitor in
  sleep (Float.of_int seconds);
  let stop = Traffic.now monitor in
  sleep 0.1;
  Traffic.read monitor
  >>= fun (source, hub) ->
  report
    trace
    Locale.(get baseline)
    ~start
    ~stop
    (Stress.clocks source)
    (Stress.clocks hub)

(* Keep capturing for another 150 ms after the send deadline. The response and CC
   checks include late arrivals, while Clock analysis uses the original window. *)
let measure trace ~sleep monitor ~duration ~rate ~response_channel sender =
  Stdio.printf
    "%s\n%!"
    (Locale.(render duration)
       ~mode:
         (if Option.is_some sender then Locale.(get sending) else Locale.(get passive))
       ~seconds:duration
       ());
  let start = Traffic.now monitor in
  let stop = start +. (Float.of_int duration *. 1000.) in
  let sent =
    match sender with
    | None ->
      sleep (Float.of_int duration);
      None
    | Some emit -> Some (generate ~sleep monitor emit ~rate ~start ~stop)
  in
  sleep 0.15;
  inspect trace monitor ~start ~stop ~sent ~response_channel

(* Keep the three integer settings distinct across the parse/run boundary. *)
type options =
  { file : string
  ; pid : int option
  ; baseline : int
  ; duration : int
  ; rate : int
  ; send : bool
  ; response_channel : int option
  }

(* Validate the path and the passive baseline before opening a sender. Leave the
   output port unopened unless the operator requested transmission. *)
let run { file; pid; baseline; duration; rate; send; response_channel } ~sleep =
  let open Or_error.Monad_infix in
  (if Option.exists response_channel ~f:(fun n -> n < 1 || n > 16)
   then Or_error.error_string Locale.(get response_range)
   else Stress.validate ~baseline ~duration ~rate)
  >>= fun () ->
  App.load file
  >>= Stress.route
  >>= fun (edge : Plan.edge) ->
  Stdio.printf
    "%s\n%!"
    (Locale.(render baseline_prompt)
       ~source:edge.source
       ~destination:edge.destination
       ~seconds:baseline
       ());
  Traffic.with_monitor edge (fun monitor ->
    Diagnostics.with_trace
      ~sleep
      ~clock:(fun () -> Traffic.now monitor)
      pid
      (fun trace ->
         background trace ~sleep monitor baseline
         >>= fun () ->
         (if send then Or_error.map (Traffic.sender monitor) ~f:Option.some else Ok None)
         >>= measure trace ~sleep monitor ~duration ~rate ~response_channel))

let integer name default doc =
  Arg.(value & opt int default & info [ name ] ~docv:"N" ~doc)

let baseline = integer "baseline" 12 Locale.(get baseline_help)
let duration = integer "duration" 60 Locale.(get duration_help)
let rate = integer "rate" 500 Locale.(get rate_help)

let response_channel =
  Arg.(
    value
    & opt (some int) None
    & info [ "response-channel" ] ~docv:"CH" ~doc:Locale.(get response_help))

let send = Arg.(value & flag & info [ "send" ] ~doc:Locale.(get send_help))

let term config =
  let open Term.Syntax in
  let+ file = config
  and+ pid =
    Arg.(
      value
      & opt (some int) None
      & info [ "trace-pid" ] ~docv:"PID" ~doc:Locale.(get trace_help))
  and+ baseline = baseline
  and+ duration = duration
  and+ rate = rate
  and+ send = send
  and+ response_channel = response_channel in
  run { file; pid; baseline; duration; rate; send; response_channel }
