(** The router writes runtime events. Only the external monitor reads and
    correlates them. No instrumentation runs inside a MIDI read callback. *)
open Base

module Locale = Patch_domain.Locale
module R = Runtime_events

type R.User.tag += Wake_lag

let name = "midipatch.wake_lag_ns"
let lag = R.User.register name Wake_lag R.Type.int
let now () = R.Timestamp.(to_int64 (get_current ()))

type stage =
  | Prepare
  | Present

type R.User.tag += Frame of stage

let stage_name = function
  | Prepare -> "midipatch.prepare"
  | Present -> "midipatch.present"

let register s = R.User.register (stage_name s) (Frame s) R.Type.int
let prepare = register Prepare
let present = register Present
let active = Atomic.make false

let time stage f =
  if not (Atomic.get active)
  then f ()
  else (
    let event =
      match stage with
      | Prepare -> prepare
      | Present -> present
    in
    let start = now () in
    let result = f () in
    R.User.write event (Int64.to_int_exn Int64.(now () - start));
    result)

(** Sample the routing scheduler, including OS timer and dispatch delay.
    Restart the deadline after each wake rather than catching up. *)
let rec heartbeat sleep () =
  let before = now () in
  sleep 0.010;
  let late = Int64.(now () - before - 10_000_000L) in
  R.User.write lag (Int.max 0 (Int64.to_int_exn late));
  heartbeat sleep ()

let with_probe ~sleep enabled run =
  if not enabled
  then run ()
  else (
    R.start ();
    Stdio.eprintf
      "%s\n%!"
      (Locale.(render trace_file)
         ~pid:(Unix.getpid ())
         ~path:(Option.value_exn (R.path ()))
         ());
    Eio.Switch.run (fun sw ->
      Eio.Fiber.fork_daemon ~sw (heartbeat sleep);
      Atomic.set active true;
      Stdlib.Fun.protect run ~finally:(fun () -> Atomic.set active false)))

type kind =
  | Runtime of R.runtime_phase
  | Scheduler
  | Ui of stage

type span =
  { ring : int
  ; kind : kind
  ; first : float
  ; last : float
  }

type trace =
  { mutable spans : span list
  ; mutable lost : int
  }

type t = trace * (unit -> unit)

let relevant = function
  | R.EV_MINOR
  | EV_MAJOR
  | EV_MAJOR_SLICE
  | EV_MAJOR_GC_STW
  | EV_STW_HANDLER
  | EV_STW_LEADER -> true
  | _ -> false

(** Bracket a Mach clock read to translate nanoseconds to monitor milliseconds. *)
let timebase clock =
  let before = now () in
  let origin = clock () in
  let center = Int64.(before + ((now () - before) / 2L)) in
  fun stamp ->
    origin +. (Int64.to_float Int64.(R.Timestamp.to_int64 stamp - center) /. 1e6)

let callbacks state ms =
  let starts = Stdlib.Hashtbl.create 32 in
  let begin_phase ring at phase =
    if relevant phase then Stdlib.Hashtbl.replace starts (ring, phase) (ms at)
  in
  let record ring kind first last =
    if Float.(last >= 0.) then state.spans <- { ring; kind; first; last } :: state.spans
  in
  let end_phase ring at phase =
    Option.iter
      (Stdlib.Hashtbl.find_opt starts (ring, phase))
      ~f:(fun first ->
        Stdlib.Hashtbl.remove starts (ring, phase);
        record ring (Runtime phase) first (ms at))
  in
  let lost_events _ n =
    Stdlib.Hashtbl.clear starts;
    state.lost <- state.lost + n
  in
  let wake ring at event ns =
    let key = R.User.name event in
    let kind =
      if String.equal key name
      then Some Scheduler
      else if String.equal key (stage_name Prepare)
      then Some (Ui Prepare)
      else if String.equal key (stage_name Present)
      then Some (Ui Present)
      else None
    in
    Option.iter kind ~f:(fun kind ->
      let last = ms at in
      record ring kind (last -. (Float.of_int ns /. 1e6)) last)
  in
  R.Callbacks.create ~runtime_begin:begin_phase ~runtime_end:end_phase ~lost_events ()
  |> R.Callbacks.add_user_event R.Type.int wake

let rec poll sleep drain () =
  sleep 0.1;
  drain ();
  poll sleep drain ()

let with_trace ~sleep ~clock pid run =
  Option.value_map
    pid
    ~default:(fun () -> run None)
    ~f:(fun id () ->
      let dir =
        Option.value (Stdlib.Sys.getenv_opt "OCAML_RUNTIME_EVENTS_DIR") ~default:"."
      in
      let cursor = R.create_cursor (Some (dir, id)) in
      Eio.Switch.run (fun sw ->
        Eio.Switch.on_release sw (fun () -> R.free_cursor cursor);
        let state = { spans = []; lost = 0 } in
        let cb = callbacks state (timebase clock) in
        let drain () = ignore (R.read_poll cursor cb None) in
        drain ();
        state.lost <- 0;
        Eio.Fiber.fork_daemon ~sw (poll sleep drain);
        run (Some (state, drain))))
    ()

let duration s = s.last -. s.first
let overlap a b s = Float.(s.first <= b && s.last >= a)

let details spans (i, (a, b)) =
  let hits = List.filter spans ~f:(overlap (Float.min a b) (Float.max a b)) in
  let labels =
    List.map hits ~f:(fun s ->
      let label =
        match s.kind with
        | Scheduler -> "Eio"
        | Ui stage -> stage_name stage
        | Runtime phase -> R.runtime_phase_name phase
      in
      Printf.sprintf "%s/D%d %.4f" label s.ring (duration s))
  in
  Stdio.printf
    "%s\n%!"
    (Locale.(render clock_overlap)
       ~index:(i + 1)
       ~time:a
       ~delta:(b -. a)
       ~spans:
         (if List.is_empty labels
          then Locale.(get none_found)
          else String.concat ~sep:", " labels)
       ())

(** Count each late wake once, even when several frames intersect it. *)
let frame_report stage frames wakes =
  let matches =
    List.filter frames ~f:(fun span ->
      match span.kind with
      | Ui s -> phys_equal s stage
      | _ -> false)
  in
  if not (List.is_empty matches)
  then (
    let longest = List.fold matches ~init:0. ~f:(fun m s -> Float.max m (duration s)) in
    let hits =
      List.count wakes ~f:(fun w -> List.exists matches ~f:(overlap w.first w.last))
    in
    Stdio.printf
      "%s\n%!"
      (Locale.(render frames)
         ~stage:(stage_name stage)
         ~count:(List.length matches)
         ~longest
         ~hits
         ~total:(List.length wakes)
         ()))

let report ((state, drain) : t) ~start ~stop pairs =
  drain ();
  let spans = List.filter state.spans ~f:(overlap start stop) in
  let frames, spans =
    List.partition_tf spans ~f:(fun s ->
      match s.kind with
      | Ui _ -> true
      | _ -> false)
  in
  let wakes, phases =
    List.partition_tf spans ~f:(fun s ->
      match s.kind with
      | Scheduler -> true
      | _ -> false)
  in
  Stdio.printf
    "%s\n%!"
    (Locale.(render gc)
       ~phases:(List.length phases)
       ~wakes:(List.length wakes)
       ~lost:state.lost
       ());
  if List.is_empty wakes
  then Stdio.eprintf "%s\n%!" Locale.(get no_eio)
  else (
    let stats =
      Patch_domain.Statistics.summarize (List.map wakes ~f:duration) |> Or_error.ok_exn
    in
    Stdio.printf
      "%s\n%!"
      (Locale.(render lag) ~p95:stats.p95 ~p99:stats.p99 ~maximum:stats.maximum ()));
  let slow = List.filter wakes ~f:(fun w -> Float.(duration w >= 100.)) in
  Stdio.printf "%s\n%!" (Locale.(render late_count) ~count:(List.length slow) ());
  List.iter [ Prepare; Present ] ~f:(fun stage -> frame_report stage frames slow);
  let size (_, (a, b)) = Float.abs (b -. a) in
  let ranked =
    List.mapi pairs ~f:(fun i pair -> i, pair)
    |> List.sort ~compare:(fun a b -> Float.compare (size b) (size a))
  in
  List.iter (List.take ranked 5) ~f:(details state.spans)
