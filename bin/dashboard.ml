(** The terminal owns its model. Only the routing domain touches the relay. *)

open Base
open Dashboard_model
module Midi = Core_midi.Client

let available () =
  Unix.isatty Unix.stdin
  && Unix.isatty Unix.stdout
  && Option.value_map (Stdlib.Sys.getenv_opt "TERM") ~default:false ~f:(fun s ->
    not (String.is_empty s || String.equal s "dumb"))

module Term = Notty_unix.Term

type terminal =
  { term : Term.t
  ; mutable previous : Screen.t option
  }

let size ui = Term.size ui.term

let present ui frame =
  let output = Screen.diff ui.previous frame in
  if not (String.is_empty output)
  then (
    Stdio.Out_channel.output_string Stdio.stdout output;
    Stdio.Out_channel.flush Stdio.stdout);
  ui.previous <- Some frame

let draw t ui =
  let frame = Diagnostics.time Prepare (fun () -> Dashboard_view.draw t (size ui)) in
  Diagnostics.time Present (fun () -> present ui frame)

let execute t ~quit ~reload = function
  | "1" -> select t Routes
  | "2" -> select t Pattern
  | "3" -> select t Timeline
  | "4" -> select t Console
  | " " | "freeze" -> freeze t
  | "+" | "=" -> t.zoom <- Int.max 1 (t.zoom / 2)
  | "-" -> t.zoom <- Int.min 4 (t.zoom * 2)
  | "q" | "quit" -> quit ()
  | "r" | "reload" ->
    reload ();
    log t Info "Запрошено перечитывание конфигурации"
  | "c" | "clear" ->
    t.log <- [];
    t.back <- 0;
    Option.iter t.held ~f:(fun h -> h.log <- [])
  | "help" | "?" -> log t Midi_event "1–4   freeze   reload   clear   quit   help"
  | "" -> ()
  | _ -> log t Warning "Неизвестная команда. Справка — :help"

type action =
  | Execute of string
  | Edit of string option
  | Scroll of int
  | Toggle_routes
  | Pan of int
  | Ignore

(* A colon enters command mode. Outside it, printable keys dispatch immediately.
   Bound the editable command to 40 ASCII characters. *)
let character mode s =
  match mode with
  | None when String.equal s ":" -> Edit (Some "")
  | None -> Execute s
  | Some input -> Edit (Some (String.prefix (input ^ s) 40))

(* Handle Ctrl+C even in command mode because the terminal can deliver it as a key
   rather than a process signal. *)
let decode command ((key, mods) : Notty.Unescape.key) =
  match key, command with
  | `ASCII ('C' | 'c'), _ when List.mem mods `Ctrl ~equal:Poly.equal -> Execute "quit"
  | `Tab, None -> Toggle_routes
  | `Escape, _ -> Edit None
  | `Enter, Some s -> Execute (String.strip s)
  | `Backspace, Some s -> Edit (Some (String.drop_suffix s 1))
  | `Arrow `Left, None -> Pan (-1)
  | `Arrow `Right, None -> Pan 1
  | `Arrow `Up, None -> Scroll (-1)
  | `Arrow `Down, None -> Scroll 1
  | `Uchar u, mode when Stdlib.Uchar.to_int u = 32 -> character mode " "
  | `ASCII ch, mode -> character mode (String.of_char ch)
  | _ -> Ignore

let handle t ui execute = function
  | Execute s ->
    t.command <- None;
    execute s
  | Edit input -> t.command <- input
  | Toggle_routes -> if phys_equal t.view Routes then toggle_routes t
  | Pan delta when phys_equal t.view Routes && not t.tree ->
    let w, h = size ui in
    let last = (Dashboard_view.matrix (visible t) w h).last_x in
    t.lane <- Int.max 0 (Int.min last (Int.min last t.lane + delta))
  | Pan delta ->
    let w, h = size ui in
    let tracks = Patch_domain.Tracker.lanes (visible t).tracker in
    let count =
      match t.view with
      | Pattern -> (w - 6) / 22
      | Timeline ->
        Tracker_view.timeline_capacity (Dashboard_view.tracker_bottom h) tracks
      | Routes | Console -> 0
    in
    let last = List.length tracks - count in
    if count > 0 then t.lane <- Int.max 0 (Int.min (Int.min t.lane last + delta) last)
  | Scroll delta ->
    let data = visible t in
    let h = snd (size ui) in
    let clamp n last = Int.max 0 (Int.min n last) in
    (match t.view with
     | Routes ->
       let last =
         if t.tree
         then Dashboard_view.tree_last data h
         else (Dashboard_view.matrix data (fst (size ui)) h).last_y
       in
       t.offset <- clamp (Int.min last t.offset + delta) last
     | Console -> t.back <- clamp (t.back - delta) (List.length data.log - (h - 4))
     | Pattern | Timeline ->
       let stride =
         match t.view with
         | Timeline -> t.zoom
         | _ -> 1
       in
       t.back <- clamp (t.back - (delta * stride)) (List.length data.tracker.rows - 1))
  | Ignore -> ()

(* Wait for readability through Eio before reading bytes. Keep the decoder across
   reads for split key sequences and redraw once per batch. End of input requests an
   orderly shutdown. *)
let keys t ui ~quit ~reload =
  let decoder = Notty.Unescape.create () in
  let buffer = Bytes.create 256 in
  let execute = execute t ~quit ~reload in
  let rec read () =
    Eio_unix.await_readable Unix.stdin;
    match Unix.read Unix.stdin buffer 0 (Bytes.length buffer) with
    | exception Unix.Unix_error ((EINTR | EAGAIN), _, _) -> read ()
    | 0 ->
      quit ();
      `Stop_daemon
    | n ->
      Notty.Unescape.input decoder buffer 0 n;
      drain ()
  and drain () =
    match Notty.Unescape.next decoder with
    | `Key k ->
      handle t ui execute (decode t.command k);
      drain ()
    | `Await ->
      draw t ui;
      read ()
    | `End ->
      quit ();
      `Stop_daemon
    | _ -> drain ()
  in
  read ()

(** The router never waits for a renderer. Bound the unread activity to
    one history window and warnings to the console capacity. *)
type batch =
  { routes : Patch_domain.Plan.routes option
  ; frames : (int * Patch_domain.Activity.t) list list
  ; warnings : string list
  }

let empty = { routes = None; frames = []; warnings = [] }

(* The consumer may take the current batch during an update. Retry the
   pure update only, never the destructive relay drain. *)
let rec publish box update =
  let before = Atomic.get box in
  if not (Atomic.compare_and_set box before (update before)) then publish box update

let report box routes = publish box (fun b -> { b with routes = Some routes })

let warn box error =
  let message = Error.to_string_hum error in
  publish box (fun b -> { b with warnings = message :: List.take b.warnings 99 })

let rec collect ~sleep box monitor () =
  sleep 0.1;
  let append frame =
    publish box (fun b -> { b with frames = frame :: List.take b.frames 9 })
  in
  Stdlib.Result.fold (Midi.drain monitor) ~ok:append ~error:(warn box);
  collect ~sleep box monitor ()

let consume t box =
  let batch = Atomic.exchange box empty in
  Option.iter batch.routes ~f:(update_routes t);
  List.iter (List.rev batch.frames) ~f:(sample t);
  List.iter (List.rev batch.warnings) ~f:(log t Warning);
  Option.is_some batch.routes

(** Pulses between two steps only affect the display when the tempo changes. *)
let same_grid (a : Patch_domain.Tracker.t) (b : Patch_domain.Tracker.t) =
  let module T = Patch_domain.Tracker in
  phys_equal a.rows b.rows
  && Option.equal Float.equal (T.bpm a) (T.bpm b)
  && Bool.equal a.overflow b.overflow
  && Option.equal Int.equal a.master b.master

let same_page before t =
  phys_equal before.log t.log
  &&
  match t.view with
  | Pattern | Timeline -> same_grid before.tracker t.tracker
  | Console -> true
  | Routes -> Map.equal (List.equal Patch_domain.Activity.equal) before.history t.history

(** Read the newest batch at each refresh. No queued terminal images
    need replaying after a slow write. *)
let rec tick ~sleep t ui box last_size () =
  sleep 0.1;
  let before = { t with held = None } in
  let routes_changed = consume t box in
  let next = size ui in
  let unchanged =
    Option.is_some ui.previous
    && [%equal: int * int] last_size next
    && (Option.is_some t.held || ((not routes_changed) && same_page before t))
  in
  if not unchanged then draw t ui;
  tick ~sleep t ui box next ()

let terminal ~domains ~sleep ~quit ~reload box () =
  Eio.Switch.run (fun sw ->
    let t = create ~domains in
    let term = Term.create ~dispose:false ~mouse:false ~bpaste:false () in
    Eio.Switch.on_release sw (fun () -> Term.release term);
    let ui = { term; previous = None } in
    Eio.Fiber.fork_daemon ~sw (tick ~sleep t ui box (size ui));
    keys t ui ~quit ~reload)

let start ~ui_mgr ~runloop monitor ~sleep ~quit ~reload run =
  let box = Atomic.make empty in
  let domains = (if Option.is_some ui_mgr then 3 else 1) + Bool.to_int runloop in
  let display = terminal ~domains ~sleep ~quit ~reload box in
  let launch () =
    match ui_mgr with
    | None -> display ()
    | Some mgr -> Eio.Domain_manager.run mgr display
  in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork_daemon ~sw launch;
    Eio.Fiber.fork_daemon ~sw (collect ~sleep box monitor);
    run ~report:(report box) ~warn:(warn box))
