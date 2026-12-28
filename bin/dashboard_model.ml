(** Dashboard state owned by the UI domain. The callback publishes counters through
    the relay and never mutates this model. *)

open Base
open Patch_domain

(** Semantic categories shared by route diagnostics and the MIDI console. *)
type level =
  | Info (** Routine console message. *)
  | Connected (** Newly available edge. *)
  | Warning (** Offline route or recoverable failure. *)
  | Midi_event (** Transport or program-change notification. *)

(** Extract a history key only when both sides of the route are available. *)
let source = function
  | Route.Ready r -> Some (Endpoint.Source.to_int r.source)
  | _ -> None

(** Render the raw program value and one-based channel received from the activity
    parser. *)
let message = function
  | Activity.Program (ch, n) -> Printf.sprintf "PC %03d   CH %02d" n ch
  | Start -> "START"
  | Continue -> "CONTINUE"
  | Stop -> "STOP"

(** Histories and console entries are newest first. [offset] selects the first
    visible route. [command] distinguishes shortcut mode from an empty input line. *)
type view =
  | Routes
  | Pattern
  | Timeline
  | Console

type state =
  { mutable tree : bool
  ; mutable view : view
  ; mutable tracker : Tracker.t
  ; mutable held : state option
  ; mutable lane : int
  ; mutable zoom : int
  ; mutable back : int
  ; domains : int (** Total domains in this session. *)
  ; mutable routes : Plan.routes
    (** Latest reported availability in configuration order. *)
  ; mutable history : (int, Activity.t list, Int.comparator_witness) Map.t
    (** Up to ten frames per source reference. *)
  ; mutable log : (string * level * string) list
    (** Local time, category and text for up to 100 lines. *)
  ; mutable offset : int (** Zero-based index of the first visible matrix destination. *)
  ; mutable command : string option (** Editable command, or [None] in shortcut mode. *)
  }

(** Timestamp an entry at display time and keep the latest 100 lines. These
    wall-clock labels are unsuitable for measuring MIDI latency. *)
let log t level s =
  let tm = Unix.localtime (Unix.time ()) in
  let time = Printf.sprintf "%02d:%02d:%02d" tm.tm_hour tm.tm_min tm.tm_sec in
  t.log <- (time, level, s) :: List.take t.log 99

(** Start with an empty viewport and keyboard shortcuts enabled. *)
let create ~domains =
  { tree = true
  ; view = Routes
  ; tracker = Tracker.empty
  ; held = None
  ; lane = 0
  ; zoom = 1
  ; back = 0
  ; domains
  ; routes = []
  ; history = Map.empty (module Int)
  ; log = []
  ; offset = 0
  ; command = None
  }

(** Find the first ready edge for a source. A removed source may still have a final
    frame pending. *)
let source_name routes id =
  List.find_map routes ~f:(fun ((edge : Plan.edge), state) ->
    Option.filter (source state) ~f:(Int.equal id) |> Option.map ~f:(fun _ -> edge.source))
  |> Option.value ~default:"?"

(** Reverse each bounded event list before appending so the console reads in arrival
    order. *)
let log_events t (id, frame) =
  if not (List.is_empty frame.Activity.recent)
  then (
    let name = source_name t.routes id in
    List.iter (List.rev frame.recent) ~f:(fun event ->
      log t Midi_event (message event ^ "   " ^ name)))

(** Keep ten frames per source, about a second at the nominal refresh interval. *)
let append history (id, frame) =
  let previous = Map.find history id |> Option.value ~default:[] in
  id, { frame with Activity.trace = []; seen = 0 } :: List.take previous 9

(** Replace the history map using one frame per source. This removes stale sources
    and avoids multiplying activity by fan-out. *)
let sample t frames =
  let sources = List.filter_map t.routes ~f:(fun (_, s) -> source s) in
  t.tracker <- Tracker.sample t.tracker ~sources frames;
  (match t.view, t.held with
   | (Pattern | Timeline), None ->
     t.back <- Int.min t.back (List.length t.tracker.rows - 1)
   | _ -> ());
  List.iter frames ~f:(log_events t);
  t.history <- Map.of_alist_exn (module Int) (List.map frames ~f:(append t.history))

(** Format both endpoint names consistently for status and removal messages. *)
let log_edge t style prefix (edge : Plan.edge) =
  log t style (prefix ^ edge.source ^ " → " ^ edge.destination)

(** Log an edge only when its availability or concrete endpoint pair changes. *)
let log_change t (edge, status) =
  let previous = List.Assoc.find t.routes edge ~equal:Plan.equal_edge in
  if not (Option.equal Route.equal_availability previous (Some status))
  then (
    match status with
    | Route.Ready _ -> log_edge t Connected "+ " edge
    | _ -> log_edge t Warning "○ " edge)

(** Compare both directions of the change before replacing the list, then scroll back
    to the first route. *)
let update_routes t routes =
  List.iter routes ~f:(log_change t);
  List.iter t.routes ~f:(fun (edge, _) ->
    if not (List.Assoc.mem routes edge ~equal:Plan.equal_edge)
    then log_edge t Info "− " edge);
  t.routes <- routes;
  if Option.is_none t.held then t.offset <- 0

(** Freeze only the projection. Incoming batches continue updating the live
    state. Lists, maps and tracker rows are immutable, so a shallow copy
    captures all data without retaining another held snapshot. *)
let freeze t =
  t.held
  <- (match t.held with
      | None -> Some { t with held = None }
      | Some _ -> None);
  t.back <- 0

let visible t =
  Option.value_map t.held ~default:t ~f:(fun snapshot ->
    { t with
      routes = snapshot.routes
    ; history = snapshot.history
    ; log = snapshot.log
    ; tracker = snapshot.tracker
    })

let select t view =
  (match t.view, view with
   | (Pattern | Timeline), (Pattern | Timeline) -> ()
   | _ ->
     t.back <- 0;
     t.lane <- 0);
  t.view <- view

let toggle_routes t =
  t.tree <- not t.tree;
  t.offset <- 0;
  t.lane <- 0
