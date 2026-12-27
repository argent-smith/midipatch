(** Share display state between cooperative input, rendering and routing fibers on
    one domain. *)

open Base
open Dashboard_model
module Midi = Core_midi.Client

let available () =
  Unix.isatty Unix.stdin
  && Unix.isatty Unix.stdout
  && Option.value_map (Stdlib.Sys.getenv_opt "TERM") ~default:false ~f:(fun s ->
    not (String.is_empty s || String.equal s "dumb"))

module Term = Notty_unix.Term

let draw t ui = Term.image ui (Dashboard_view.draw t (Term.size ui))

let report t ui routes =
  update_routes t routes;
  draw t ui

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
    let rows = Dashboard_view.capacity (snd (Term.size ui)) in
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

let refresh t monitor =
  Stdlib.Result.fold (Midi.drain monitor) ~ok:(sample t) ~error:(warn t)

(* Drain every 100 ms. Compare history by value and the immutable log by identity so
   an idle terminal need only redraw on resize or changed content. *)
let rec tick ~sleep t ui monitor last_log size =
  sleep 0.1;
  let previous = t.history in
  refresh t monitor;
  let next = Term.size ui in
  let unchanged =
    phys_equal last_log t.log
    && [%equal: int * int] size next
    && Map.equal (List.equal Patch_domain.Activity.equal) previous t.history
  in
  if not unchanged then draw t ui;
  tick ~sleep t ui monitor t.log next

(* The routing fiber determines session lifetime. Its two daemon siblings are
   cancelled before the switch releases the terminal. *)
let start ~runloop monitor ~sleep ~quit ~reload run =
  Eio.Switch.run (fun sw ->
    let t = create ~runloop in
    let ui = Term.create ~dispose:false ~mouse:false ~bpaste:false () in
    Eio.Switch.on_release sw (fun () -> Term.release ui);
    Eio.Fiber.fork_daemon ~sw (fun () -> keys t ui ~quit ~reload);
    Eio.Fiber.fork_daemon ~sw (fun () -> tick ~sleep t ui monitor [] (Term.size ui));
    run ~report:(report t ui) ~warn:(warn t))
