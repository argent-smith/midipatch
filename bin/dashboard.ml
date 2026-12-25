open Base
open Dashboard_model
module Midi = Core_midi.Client

let available () =
  Unix.isatty Unix.stdin
  && Unix.isatty Unix.stdout
  && Option.value_map (Stdlib.Sys.getenv_opt "TERM") ~default:false ~f:(fun s ->
    not (String.is_empty s || String.equal s "dumb"))

let report t ui monitor routes =
  update_routes t routes;
  Result.iter monitor ~f:(fun m -> Result.iter_error (Midi.watch m routes) ~f:(warn t));
  LTerm_ui.draw ui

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

let character mode s =
  match mode with
  | None when String.equal s ":" -> Edit (Some "")
  | None -> Execute s
  | Some input -> Edit (Some (String.prefix (input ^ s) 40))

let decode command (k : LTerm_key.t) =
  match k.code, command with
  | Char ch, _ when k.control && Stdlib.Uchar.to_int ch = 99 -> Execute "quit"
  | Escape, _ -> Edit None
  | Enter, Some s -> Execute (String.strip s)
  | Backspace, Some s -> Edit (Some (String.drop_suffix s 1))
  | Up, None -> Scroll (-1)
  | Down, None -> Scroll 1
  | Char ch, mode when Stdlib.Uchar.to_int ch >= 32 && Stdlib.Uchar.to_int ch < 127 ->
    character mode (String.of_char (Stdlib.Uchar.to_char ch))
  | _ -> Ignore

let handle t ui execute = function
  | Execute s ->
    t.command <- None;
    execute s
  | Edit input -> t.command <- input
  | Scroll delta ->
    let rows = Dashboard_view.capacity (LTerm_ui.size ui).rows in
    let last = List.length t.routes - rows in
    t.offset <- Int.max 0 (Int.min (t.offset + delta) last)
  | Ignore -> ()

let rec keys t ui execute =
  let open Lwt.Infix in
  LTerm_ui.wait ui
  >>= fun event ->
  (match event with
   | Key k -> handle t ui execute (decode t.command k)
   | _ -> ());
  LTerm_ui.draw ui;
  keys t ui execute

let refresh t monitor =
  Result.iter monitor ~f:(fun m ->
    Stdlib.Result.fold (Midi.drain m) ~ok:(sample t) ~error:(warn t))

let rec tick t ui monitor last_log =
  let open Lwt.Infix in
  Lwt_unix.sleep 0.1
  >>= fun () ->
  let previous = t.history in
  refresh t monitor;
  let unchanged =
    phys_equal last_log t.log
    && Map.equal (List.equal Patch_domain.Activity.equal) previous t.history
  in
  if not unchanged then LTerm_ui.draw ui;
  tick t ui monitor t.log

let start client ~quit ~reload run =
  let open Lwt.Infix in
  let t = create () in
  let monitor = Midi.monitor client in
  Result.iter_error monitor ~f:(warn t);
  Lazy.force LTerm.stdout
  >>= fun term ->
  LTerm_ui.create term (Dashboard_view.draw t)
  >>= fun ui ->
  let serve () =
    let router = run ~report:(report t ui monitor) ~warn:(warn t) in
    Lwt.pick [ keys t ui (execute t ~quit ~reload); tick t ui monitor []; router ]
  in
  Lwt.finalize serve (fun () -> LTerm_ui.quit ui)
