(** Compose terminal images from a dashboard snapshot. Coordinates and clipping
    widths are measured in display cells. *)

open Base
open Patch_domain
open Dashboard_model
open Dashboard_theme

(** Quantize non-clock activity into a compact bar. A continuous Clock should not
    conceal note and control traffic. *)
let volume (a : Activity.t) =
  match a.notes + a.controls + a.other + List.length a.recent with
  | 0 -> "·"
  | 1 -> "▂"
  | 2 | 3 -> "▄"
  | n when n < 10 -> "▆"
  | _ -> "█"

(** Preserve configuration order on both axes. *)
let axis routes name =
  List.map routes ~f:(fun ((edge : Plan.edge), _) -> name edge)
  |> List.stable_dedup ~compare:String.compare

let label_width names =
  List.fold names ~init:16 ~f:(fun width name ->
    Int.max width (Notty.I.width (text white name) + 4))

type matrix =
  { inputs : string list
  ; outputs : string list
  ; left : int
  ; stride : int
  ; graph : bool
  ; first_row : int
  ; last_x : int
  ; last_y : int
  }

let matrix t w h =
  let inputs = axis t.routes (fun e -> e.source) in
  let outputs = axis t.routes (fun e -> e.destination) in
  let left = Int.min (label_width outputs) (w / 3) in
  let space = w - left in
  let minimum = if space >= 64 then 32 else 19 in
  let columns = Int.max 1 (space / minimum) in
  let visible = Int.max 1 (Int.min columns (List.length inputs)) in
  let stride = Int.min (Int.max 32 (label_width inputs)) (space / visible) in
  let first_row = if h >= 15 then 7 else 5 in
  let rows = Int.max 1 (h - first_row - 2) in
  let last_x = Int.max 0 (List.length inputs - columns) in
  let last_y = Int.max 0 (List.length outputs - rows) in
  let window xs start count = List.take (List.drop xs start) count in
  { inputs = window inputs (Int.min t.lane last_x) columns
  ; outputs = window outputs (Int.min t.offset last_y) rows
  ; first_row
  ; left
  ; stride
  ; graph = stride >= 32
  ; last_x
  ; last_y
  }

(** Keep the tab bar and keyboard hints in fixed cells across all views. *)
let header ctx t w =
  let count = List.length t.routes in
  let online = List.count t.routes ~f:(fun (_, s) -> Option.is_some (source s)) in
  let tabs =
    [ (Routes, Locale.(get routes), Locale.(get routes_short))
    ; (Pattern, Locale.(get pattern), Locale.(get pattern_short))
    ; (Timeline, Locale.(get timeline), Locale.(get timeline_short))
    ; (Console, Locale.(get console), Locale.(get console_short))
    ]
  in
  let wide = w >= 90 in
  let brand = if wide then 13 else 4
  and stride = if wide then 13 else 8 in
  fill ctx 0 0 brand badge (if wide then " MIDIPATCH" else " MP");
  List.iteri tabs ~f:(fun i (view, long, short) ->
    let ink =
      if phys_equal view t.view then themed white current else themed quiet panel
    in
    fill
      ctx
      0
      (brand + (i * stride))
      stride
      ink
      (Printf.sprintf " %d %s" (i + 1) (if wide then long else short)));
  let x = brand + (4 * stride) in
  let status =
    if Option.is_some t.held then Locale.(get held_status) else Locale.(get live_status)
  in
  let ink = if Option.is_some t.held || online < count then amber else live in
  fill
    ctx
    0
    x
    (w - x - 10)
    (themed ink panel)
    (Printf.sprintf " %s %d/%d" status online count);
  fill ctx 0 (w - 10) 10 (themed violet panel) (Printf.sprintf " TUI / %dD" t.domains)

(** Use the newest three frames for indicator persistence. Draw the longer history
    from oldest to newest. *)
let activity ctx ~meters ~graph y (history : Activity.t list) =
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
      (meters + 20)
      accent
      (String.make (10 - List.length history) ' '
       ^ String.concat (List.rev_map history ~f:volume))

(** Each column samples its source once, regardless of fan-out. *)
let input ctx t l i name =
  let x = l.left + (i * l.stride) in
  fill ctx 2 x (l.stride - 1) (equipment t name) (" " ^ name);
  write ctx 3 x white "NT  CC  PC  CK  +";
  if l.graph then write ctx 3 (x + 20) violet Locale.(get flow);
  let history =
    List.find_map t.routes ~f:(fun ((edge : Plan.edge), status) ->
      if String.equal edge.source name then source status else None)
    |> Option.bind ~f:(Map.find t.history)
  in
  activity ctx ~meters:x ~graph:l.graph 4 (Option.value history ~default:[])

let connection = function
  | None -> quiet, "·"
  | Some (Route.Ready _) -> live, Locale.(get connected)
  | Some Missing_source -> amber, Locale.(get no_input)
  | Some Missing_destination -> amber, Locale.(get no_output)
  | Some Missing_both -> amber, Locale.(get no_ports)

let output ctx t l i destination =
  let y = l.first_row + i in
  let bg = if i % 2 = 0 then stripe else Notty.A.empty in
  fill ctx y 0 (l.left - 1) (equipment t destination) (" " ^ destination);
  List.iteri l.inputs ~f:(fun j source ->
    let edge = Plan.{ source; destination } in
    let ink, mark = connection (List.Assoc.find t.routes edge ~equal:Plan.equal_edge) in
    let width = l.stride - 1 in
    fill ctx y (l.left + (j * l.stride)) width (themed ink bg) (" " ^ mark))

(** A shared console strip becomes a scrollable page in view four. *)
let console ctx t w h top =
  let skip = if phys_equal t.view Console then t.back else 0 in
  let lines = List.take (List.drop t.log skip) (h - top - 2) in
  fill
    ctx
    top
    0
    w
    (themed violet panel)
    (Locale.(render console_title) ~count:(List.length t.log) ());
  List.iteri (List.rev lines) ~f:(fun i (time, level, s) ->
    let y = top + 1 + i in
    write ctx y 1 quiet time;
    put ctx y 11 (clip (style level) (w - 12) s))

let footer ctx t w h =
  let hints =
    match t.view with
    | Routes when t.tree -> Locale.(get tree_hint)
    | Routes -> Locale.(get matrix_hint)
    | Pattern -> Locale.(get pattern_hint)
    | Timeline -> Locale.(get timeline_hint)
    | Console -> Locale.(get console_hint)
  in
  let ink, line =
    match t.command with
    | Some s -> accent, ": " ^ s ^ "▏"
    | None ->
      let hold =
        if Option.is_some t.held
        then Locale.(get live_status)
        else Locale.(get held_status)
      in
      quiet, Printf.sprintf " 1–4   SPACE %s   :   Q    %s" hold hints
  in
  fill ctx (h - 1) 0 w (themed ink panel) line

(** Give the tree two extra rows of breathing room when the console can still show four events. *)
let route_console ctx t w h bottom =
  let extra = if t.tree then Int.max 0 (Int.min 2 (h - bottom - 8)) else 0 in
  let top = bottom + 2 + extra in
  if top <= h - 3 then console ctx t w h top

let routes ctx t w h =
  let l = matrix t w h in
  write ctx 1 1 violet Locale.(get matrix);
  write ctx 1 17 quiet Locale.(get unrouted);
  write ctx 2 1 violet Locale.(get input_axis);
  write ctx (l.first_row - 1) 1 violet Locale.(get output_axis);
  List.iteri l.inputs ~f:(input ctx t l);
  List.iteri l.outputs ~f:(output ctx t l);
  if List.is_empty t.routes then write ctx 5 1 quiet Locale.(get no_routes);
  let bottom =
    if List.is_empty t.routes then 5 else l.first_row + List.length l.outputs - 1
  in
  let scroll = l.last_x + l.last_y > 0 in
  if scroll
  then
    write
      ctx
      (bottom + 1)
      1
      violet
      (Locale.(render viewport)
         ~first_input:(1 + Int.min t.lane l.last_x)
         ~last_input:(Int.min t.lane l.last_x + List.length l.inputs)
         ~inputs:(l.last_x + List.length l.inputs)
         ~first_output:(1 + Int.min t.offset l.last_y)
         ~last_output:(Int.min t.offset l.last_y + List.length l.outputs)
         ~outputs:(l.last_y + List.length l.outputs)
         ());
  route_console ctx t w h (bottom + Bool.to_int scroll)

(** Fold only unambiguous single-edge roots into a second source.
    Matching port names imply no guarantee of internal MIDI forwarding.
    Cycles and shared targets stay as independent fan-outs. *)
let branches t =
  let names = axis t.routes (fun e -> e.source) in
  let outgoing name =
    List.filter t.routes ~f:(fun ((e : Plan.edge), _) -> String.equal name e.source)
  in
  let incoming name =
    List.filter t.routes ~f:(fun ((e : Plan.edge), _) -> String.equal name e.destination)
  in
  let feeder name =
    match incoming name with
    | [ (edge, status) ]
      when List.is_empty (incoming edge.source) && List.length (outgoing edge.source) = 1
      -> Some (edge.source, status)
    | _ -> None
  in
  let roots = List.filter_map names ~f:feeder in
  List.filter_map names ~f:(fun name ->
    if List.Assoc.mem roots name ~equal:String.equal
    then None
    else Some (feeder name, name, outgoing name))

(** Split large fan-outs into pages with their own source and meters. *)
let pages t h =
  let capacity = Int.max 1 (h - 8) in
  List.concat_map (branches t) ~f:(fun (root, name, edges) ->
    List.map (List.chunks_of edges ~length:capacity) ~f:(fun part -> root, name, part))

let tree_last t h = Int.max 0 (List.length (pages t h) - 1)

let samples t name =
  List.find_map t.routes ~f:(fun ((edge : Plan.edge), status) ->
    if String.equal edge.source name then source status else None)
  |> Option.bind ~f:(Map.find t.history)
  |> Option.value ~default:[]

let wire history =
  let busy (a : Activity.t) =
    a.notes + a.controls + a.programs + a.other + a.clocks > 0
  in
  if List.exists (List.take history 3) ~f:busy then accent else quiet

let node ctx t y x width online name =
  write ctx y x (if online then live else amber) (if online then "●" else "○");
  fill ctx y (x + 2) (width - 2) (if online then equipment t name else amber) (" " ^ name)

let available_in = function
  | Route.Missing_source | Missing_both -> false
  | _ -> true

let available_out = function
  | Route.Missing_destination | Missing_both -> false
  | _ -> true

let link history status = if Option.is_some (source status) then wire history else amber

let junction i mid last =
  if last = 0
  then "──"
  else if i = 0
  then if mid = 0 then "─┬" else " ┌"
  else if i = last
  then " └"
  else if i = mid
  then "─┼"
  else " ├"

let tree_meters ctx t w y names =
  let x = Int.min (label_width names) (w - 31) in
  write ctx y 1 violet Locale.(get activity);
  write ctx y x white Locale.(get meters);
  List.iteri names ~f:(fun i name ->
    let row = y + 1 + i in
    put ctx row 1 (clip (equipment t name) (x - 2) name);
    activity ctx ~meters:x ~graph:true row (samples t name))

(** Wide terminals keep the meters on their own device. Limit the
    span of each label so a larger terminal never stretches the wires. *)
let device ctx t ~inline ~pad y x width online name =
  node ctx t y x width online name;
  if inline
  then (
    write ctx (y + 1 + pad) (x + 2) violet Locale.(get meters);
    activity ctx ~meters:(x + 2) ~graph:true (y + 2 + pad) (samples t name))

(** Reserve the footer and meters before spending spare rows on whitespace. *)
let tree_spacing h last =
  let gap = if h >= 9 + (last * 2) then 2 else 1 in
  let spare = h - 8 - (last * gap) in
  let legend = if spare >= 1 then 2 else 1 in
  let pad = if spare >= 3 then 1 else 0 in
  let top = legend + 2 + (if spare >= 2 then 1 else 0) + pad in
  legend, top, gap, pad

let branch ctx t w h count i (root, name, edges) =
  let last = List.length edges - 1 in
  let legend, top, gap, pad = tree_spacing h last in
  let title =
    text
      violet
      (if count = 1
       then Locale.(get routing)
       else Locale.(render routing_page) ~page:(i + 1) ~total:count ())
  in
  let x = 1 + Notty.I.width title + 2 in
  put ctx legend 1 title;
  write ctx legend x accent Locale.(get signal);
  write ctx legend (x + 11) amber Locale.(get missing_port);
  let mid = last / 2 in
  let y = top + (mid * gap) in
  let names = Option.value_map root ~default:[ name ] ~f:(fun (p, _) -> [ p; name ]) in
  let budget = if Option.is_some root then (w - 15) / 3 else (w - 8) / 2 in
  let width = Int.min budget (Int.max 33 (label_width names)) in
  let inline = width >= 33 in
  let x = if Option.is_some root then width + 7 else 1 in
  let split = x + width in
  let dest = split + 7 in
  let history = samples t name in
  let draw = device ctx t ~inline ~pad y in
  Option.iter root ~f:(fun (parent, status) ->
    draw 1 width (available_in status) parent;
    write ctx y (width + 1) (link (samples t parent) status) " ───▶ ");
  draw x width (available_in (snd (List.hd_exn edges))) name;
  List.iteri edges ~f:(fun i ((edge : Plan.edge), status) ->
    let row = top + (i * gap) in
    write ctx row split (wire history) (junction i mid last);
    write ctx row (split + 2) (link history status) "───▶ ";
    let size = Int.min (w - dest) (label_width [ edge.destination ]) in
    node ctx t row dest size (available_out status) edge.destination;
    if gap = 2 && i < last then write ctx (row + 1) (split + 1) (wire history) "│");
  if inline
  then (
    Option.iter root ~f:(fun _ -> write ctx (y - 1 - pad) 1 violet Locale.(get source));
    write
      ctx
      (y - 1 - pad)
      x
      violet
      (if Option.is_some root then Locale.(get hub) else Locale.(get source));
    write ctx (top - 1 - pad) dest violet Locale.(get destinations);
    route_console ctx t w h (Int.max (top + (last * gap)) (y + 2 + pad)))
  else (
    let bottom = top + (last * gap) in
    let margin = if bottom + 3 + List.length names < h then 2 else 1 in
    tree_meters ctx t w (bottom + margin) names;
    route_console ctx t w h (bottom + margin + List.length names))

let tree ctx t w h =
  let all = pages t h in
  let count = List.length all in
  if count = 0
  then (
    write ctx 2 1 quiet Locale.(get no_routes);
    route_console ctx t w h 2)
  else (
    let i = Int.min (count - 1) t.offset in
    branch ctx t w h count i (List.nth_exn all i))

let tracker_bottom h = if h >= 15 then h - Int.min 8 (h / 4) else h - 1

let draw state (w, h) =
  let t = visible state in
  let ctx = Screen.create (w, h) in
  if w < 56 || h < 9
  then write ctx 0 0 amber Locale.(get too_small)
  else (
    header ctx t w;
    let top = tracker_bottom h in
    (match t.view with
     | Routes when t.tree -> tree ctx t w h
     | Routes -> routes ctx t w h
     | Console -> console ctx t w h 2
     | Pattern | Timeline ->
       let render =
         if phys_equal t.view Pattern then Tracker_view.pattern else Tracker_view.timeline
       in
       render ctx t w top;
       if top < h - 1 then console ctx t w h top);
    footer ctx t w h);
  ctx
