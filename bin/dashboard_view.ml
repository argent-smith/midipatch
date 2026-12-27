(** Compose terminal images from a dashboard snapshot. Coordinates and clipping
    widths are measured in display cells. *)

open Base
open Patch_domain
open Dashboard_model
module I = Notty.I

(** Build a true-color foreground attribute from eight-bit components. *)
let color r g b = Notty.A.fg (Notty.A.rgb_888 ~r ~g ~b)

(** Highlight commands, controller traffic and timing pulses. *)
let accent = color 66 197 213

(** Secondary labels, inactive meters and timestamps. *)
let quiet = color 130 143 162

(** Available routes and note activity. *)
let live = color 61 199 142

(** Warnings, missing endpoints and program changes. *)
let amber = color 238 162 71

(** Map each console category to the same palette used for the corresponding route
    state. *)
let style = function
  | Info -> quiet
  | Connected -> live
  | Warning -> amber
  | Midi_event -> accent

(** Replace ASCII control characters in device names and diagnostics before
    rendering. *)
let clean s =
  String.map s ~f:(fun c -> if Char.to_int c < 32 || Char.to_int c = 127 then ' ' else c)

(** Substitute a warning marker when the terminal backend rejects a string. *)
let text style s =
  try I.string style (clean s) with
  | Invalid_argument _ -> I.string amber "?"

(** Keep both ends of a long label. The suffix often distinguishes multiple ports on
    the same device. *)
let clip style n s =
  let image = text style s in
  let len = I.width image in
  if len <= n
  then image
  else (
    let left = (n - 1) / 2 in
    I.hcat
      [ I.hcrop 0 (len - left) image
      ; text style "…"
      ; I.hcrop (len - (n - 1 - left)) 0 image
      ])

(** Quantize non-clock activity into a compact bar. A continuous Clock should not
    conceal note and control traffic. *)
let volume (a : Activity.t) =
  match a.notes + a.controls + a.other + List.length a.recent with
  | 0 -> "·"
  | 1 -> "▂"
  | 2 | 3 -> "▄"
  | n when n < 10 -> "▆"
  | _ -> "█"

(** Geometry for one frame. [meters] and [dest] are column positions. Both endpoint
    labels share [width]. *)
type layout =
  { w : int (** Terminal width in cells. *)
  ; h : int (** Terminal height in rows. *)
  ; rows : int (** Number of visible routes. *)
  ; offset : int (** First route after clamping the scroll position. *)
  ; graph : bool (** Whether the history fits alongside the indicators. *)
  ; meters : int (** Leftmost activity column. *)
  ; width : int (** Cell budget for each endpoint name. *)
  ; dest : int (** Column at which the destination starts. *)
  }

(** Reserve space for the heading, console and command line while keeping at least
    one route visible. *)
let capacity height = Int.max 1 (height - 8)

(** Clamp the viewport after resize and hide the history graph below 78 columns. *)
let layout t w h =
  let count = List.length t.routes in
  let rows = Int.min count (capacity h) in
  let offset = Int.min t.offset (count - rows) in
  let graph = w >= 78 in
  let meters = w - if graph then 31 else 19 in
  let width = (meters - 8) / 2 in
  let dest = width + 7 in
  { w; h; rows; offset; graph; meters; width; dest }

(** Prepend a positioned image to the layers of the current frame. Later additions
    appear on top. *)
let put ctx y x image = ctx := I.pad ~l:x ~t:y image :: !ctx

(** Place a sanitized label at a row and column. *)
let write ctx y x style s = put ctx y x (text style s)

(** Count available routes across the whole plan and show the actual rendering domain
    when space permits. *)
let header ~runloop ctx { w; rows; offset; _ } routes =
  let write = write ctx in
  let count = List.length routes in
  let ready = List.count routes ~f:(fun (_, s) -> Option.is_some (source s)) in
  write 0 1 accent "midipatch";
  write
    0
    14
    (if ready = count then live else amber)
    (Printf.sprintf "%d/%d подключено" ready count);
  if w >= 66
  then (
    let domains = if Stdlib.Domain.is_main_domain () then 1 else 2 in
    write 0 34 quiet (Printf.sprintf "TUI / %dD" (domains + Bool.to_int runloop));
    if count > rows
    then
      write
        0
        (w - 17)
        quiet
        (Printf.sprintf "%d–%d / %d" (offset + 1) (offset + rows) count))

(** Align column labels with the endpoint and activity cells of each route. *)
let columns ctx { dest; meters; graph; _ } =
  let write = write ctx in
  write 2 3 quiet "ИСТОЧНИК";
  write 2 dest quiet "ПОЛУЧАТЕЛЬ";
  write 2 meters quiet "NT  CC  PC  CK  +";
  if graph then write 2 (meters + 20) quiet "ПОТОК / 1с"

(** Use the newest three frames for indicator persistence. Draw the longer history
    from oldest to newest. *)
let activity ctx { meters; graph; _ } y (history : Activity.t list) =
  let write = write ctx in
  let recent = List.take history 3 in
  let pulse x style f =
    if List.exists recent ~f
    then write y (meters + x) style "●"
    else write y (meters + x) quiet "·"
  in
  pulse 0 live (fun a -> a.notes > 0);
  pulse 4 accent (fun a -> a.controls > 0);
  pulse 8 amber (fun a -> a.programs > 0);
  pulse 12 accent (fun a -> a.clocks > 0);
  pulse 16 live (fun a -> a.other > 0);
  if graph
  then
    write
      y
      (meters + 30 - List.length history)
      accent
      (String.concat (List.rev_map history ~f:volume))

(** Only ready routes show source activity. Missing endpoints use the meter area for
    a diagnostic. *)
let route ctx l history i ((edge : Plan.edge), status) =
  let y = i + 3 in
  let label x style name = put ctx y x (clip style l.width name) in
  let endpoints src dst style dot arrow =
    label 3 src edge.source;
    label l.dest dst edge.destination;
    write ctx y 1 style dot;
    write ctx y (l.dest - 3) quiet arrow
  in
  let normal = Notty.A.empty in
  let missing src dst reason =
    endpoints src dst amber "○" "┄";
    write ctx y l.meters amber reason
  in
  match status with
  | Route.Missing_source -> missing amber normal "нет входа"
  | Missing_destination -> missing normal amber "нет выхода"
  | Missing_both -> missing amber amber "нет обоих"
  | Ready r ->
    endpoints normal normal live "●" "→";
    (match Map.find history (Endpoint.Source.to_int r.source) with
     | None -> write ctx y l.meters quiet "—"
     | Some samples -> activity ctx l y samples)

(** Fit the newest messages into the remaining rows and reserve the last row for
    editing or shortcuts. *)
let console ctx { w; h; rows; _ } t =
  let write = write ctx
  and put = put ctx in
  let top = rows + 4 in
  write top 1 quiet ("КОНСОЛЬ   " ^ String.concat (List.init (w - 12) ~f:(fun _ -> "─")));
  let lines = List.take t.log (h - top - 3) in
  List.iteri (List.rev lines) ~f:(fun i (time, level, s) ->
    write (top + 1 + i) 1 quiet time;
    put (top + 1 + i) 11 (clip (style level) (w - 12) s));
  match t.command with
  | Some s -> write (h - 1) 1 accent (": " ^ s ^ "▏")
  | None -> write (h - 1) 1 quiet "↑↓ пути  r обновить  : команда  c очистить  q выход"

(** [draw state (width, height)] composes one image. A small terminal gets a size
    hint instead of a partially clipped table. *)
let draw t (w, h) =
  let ctx = ref [] in
  if w < 56 || h < 9
  then write ctx 0 0 amber "midipatch   ≥ 56 × 9   q выход"
  else (
    let l = layout t w h in
    header ~runloop:t.runloop ctx l t.routes;
    columns ctx l;
    List.take (List.drop t.routes l.offset) l.rows
    |> List.iteri ~f:(route ctx l t.history);
    console ctx l t);
  I.zcat !ctx
