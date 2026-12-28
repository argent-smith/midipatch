(** Two projections of the same recent MIDI steps. All formatting and
    lane selection happen on the terminal domain. *)
open Base

open Patch_domain
open Dashboard_model
open Dashboard_theme
module T = Tracker

let note_name n =
  let pitch =
    [| "C"; "C#"; "D"; "D#"; "E"; "F"; "F#"; "G"; "G#"; "A"; "A#"; "B" |].(n % 12)
  in
  let octave = (n / 12) - 1 in
  if octave < 0
  then pitch ^ "−1"
  else
    Printf.sprintf "%-2s%d" pitch octave
    |> String.map ~f:(function
      | ' ' -> '-'
      | c -> c)

let pitch = function
  | None -> quiet, "···"
  | Some (_, 0) -> pink, "OFF"
  | Some (n, _) -> accent, note_name n

let decimal = function
  | None -> "···"
  | Some n -> Printf.sprintf "%03d" n

let lanes t count =
  let all = T.lanes t.tracker in
  let offset = Int.min t.lane (Int.max 0 (List.length all - count)) in
  List.take (List.drop all offset) count

let step t = t.tracker.step - t.back
let paper i = if i = 0 then current else if i % 4 = 0 then stripe else Notty.A.empty

let status ctx t w scale =
  let clock =
    match t.tracker.master with
    | None -> Locale.(render free) ~scale ()
    | Some id ->
      let tempo =
        Option.value_map (T.bpm t.tracker) ~default:"---" ~f:(Printf.sprintf "%.1f")
      in
      Printf.sprintf
        "1/%02d  ·  %s BPM  ·  %s"
        (16 / scale)
        tempo
        (source_name t.routes id)
  in
  put ctx 1 1 (clip violet (w - 15) clock);
  write
    ctx
    1
    (w - 13)
    (if t.tracker.overflow then amber else quiet)
    (if t.tracker.overflow
     then Locale.(get overflow)
     else Printf.sprintf "%s %03X" Locale.(get row_label) (step t % T.capacity))

let field ctx y x width bg ink s = fill ctx y x width (themed ink bg) s

let pattern_cell ctx y x bg (c : T.cell) =
  let put col width color value = field ctx y (x + col) width bg color value in
  let ink, note = pitch c.note in
  let num col color n =
    put col 4 (if Option.is_some n then color else quiet) (decimal n)
  in
  put 0 5 ink note;
  num 5 amber (Option.map c.note ~f:snd);
  num 9 pink c.program;
  num 13 violet (Option.map c.control ~f:fst);
  num 17 live (Option.map c.control ~f:snd)

let no_events ctx y w = put ctx y 6 (clip quiet (w - 7) Locale.(get waiting))
let track_x i = 6 + (22 * i)

(** Group after horizontal scrolling so even a partial group has a title. *)
let pattern_header ctx t tracks =
  let groups = List.group tracks ~break:(fun (a, _) (b, _) -> a <> b) in
  let title first group =
    let id, _ = List.hd_exn group in
    let count = List.length group in
    source_title ctx t id 2 (track_x first) ((22 * count) - 1);
    first + count
  in
  ignore (List.fold groups ~init:0 ~f:title : int);
  write ctx 4 1 white Locale.(get row_label);
  List.iteri tracks ~f:(fun i (_, ch) ->
    let x = track_x i in
    fill ctx 3 x 21 (themed accent panel) (Printf.sprintf " CH %02d" ch);
    write ctx 4 x white Locale.(get note_columns))

(** Row zero is at the top. The newest visible step is highlighted. *)
let pattern ctx t w height =
  status ctx t w 1;
  let tracks = lanes t ((w - 6) / 22) in
  pattern_header ctx t tracks;
  if List.is_empty tracks
  then no_events ctx 5 w
  else (
    let rows = List.take (List.drop t.tracker.rows t.back) (height - 5) in
    List.iteri rows ~f:(fun i row ->
      let y = 4 + List.length rows - i in
      let n = step t - i in
      let bg = if i = 0 then current else paper n in
      field
        ctx
        y
        0
        5
        bg
        (if i = 0 then white else violet)
        (Printf.sprintf " %03X" (n % T.capacity));
      List.iteri tracks ~f:(fun j lane ->
        pattern_cell ctx y (track_x j) bg (T.cell row lane))))

(** Prefer the latest non-empty step in a zoom group. *)
let symbol (c : T.cell) =
  match c.program, c.note, c.control with
  | Some pc, _, _ -> pink, Printf.sprintf "P%02X" pc
  | _, Some _, _ -> pitch c.note
  | _, _, Some (_, v) -> amber, Printf.sprintf "C%02X" v
  | _ -> quiet, " · "

(** Reserve a title and its first channel together, in either scroll direction. *)
let fit_lanes height tracks =
  let rec take previous y = function
    | [] -> []
    | ((id, _) as lane) :: rest ->
      let first = not (Option.equal Int.equal previous (Some id)) in
      let row = if first then y + 1 else y in
      if row >= height then [] else (row, first, lane) :: take (Some id) (row + 1) rest
  in
  take None 3 tracks

let timeline_capacity height tracks = List.length (fit_lanes height (List.rev tracks))

let timeline_header ctx t w left (y, first, (id, ch)) =
  if first then source_title ctx t id (y - 1) 0 w;
  fill ctx y 0 (left - 1) (themed accent panel) (Printf.sprintf " CH %02d" ch)

let timeline ctx t w height =
  status ctx t w t.zoom;
  let left = 10 in
  let count = (w - left) / 5 in
  let all = T.lanes t.tracker in
  let last = List.length all - timeline_capacity height all in
  let tracks = fit_lanes height (List.drop all (Int.min t.lane last)) in
  let x i = left + (i * 5) in
  fill ctx 2 0 (left - 1) (themed white panel) Locale.(get channel);
  List.iter tracks ~f:(timeline_header ctx t w left);
  if List.is_empty tracks
  then no_events ctx 3 w
  else (
    let groups =
      List.drop t.tracker.rows t.back
      |> Fn.flip List.take (count * t.zoom)
      |> List.chunks_of ~length:t.zoom
    in
    List.iteri groups ~f:(fun i rows ->
      let n = step t - (i * t.zoom) in
      let col = x (List.length groups - i - 1) in
      let bg = if i = 0 then current else paper n in
      field ctx 2 col 5 bg white (Printf.sprintf " %03X" (n % T.capacity));
      List.iter tracks ~f:(fun (y, _, lane) ->
        let cell =
          List.find_map rows ~f:(fun row -> List.Assoc.find row lane ~equal:Poly.equal)
        in
        let ink, value = Option.value_map cell ~default:(quiet, " · ") ~f:symbol in
        field ctx y col 5 bg ink (" " ^ value))))
