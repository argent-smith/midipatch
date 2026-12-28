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
  | "q" | "quit" -> quit ()
  | "r" | "reload" ->
    reload ();
    log t Info "Запрошено перечитывание конфигурации"
  | "c" | "clear" -> t.log <- []
  | "help" | "?" -> log t Midi_event "reload   clear   quit   help"
  | "" -> ()
  | _ -> log t Warning "Неизвестная команда. Справка — :help"

type action =
  | Execute of string
  | Edit of string option
  | Scroll of int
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
  | `Escape, _ -> Edit None
  | `Enter, Some s -> Execute (String.strip s)
  | `Backspace, Some s -> Edit (Some (String.drop_suffix s 1))
  | `Arrow `Up, None -> Scroll (-1)
  | `Arrow `Down, None -> Scroll 1
  | `ASCII ch, mode -> character mode (String.of_char ch)
  | _ -> Ignore

let handle t ui execute = function
  | Execute s ->
    t.command <- None;
    execute s
  | Edit input -> t.command <- input
  | Scroll delta ->
    let rows = Dashboard_view.capacity (snd (size ui)) in
    let last = List.length t.routes - rows in
    t.offset <- Int.max 0 (Int.min (t.offset + delta) last)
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

(** Read the newest batch at each refresh. No queued terminal images
    need replaying after a slow write. *)
let rec tick ~sleep t ui box last_size () =
  sleep 0.1;
  let previous = t.history
  and last_log = t.log in
  let routes_changed = consume t box in
  let next = size ui in
  let unchanged =
    Option.is_some ui.previous
    && (not routes_changed)
    && phys_equal last_log t.log
    && [%equal: int * int] last_size next
    && Map.equal (List.equal Patch_domain.Activity.equal) previous t.history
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
