open Base
open Patch_domain

type level =
  | Info
  | Connected
  | Warning
  | Midi_event

let source = function
  | Route.Ready r -> Some (Endpoint.Source.to_int r.source)
  | _ -> None

let message = function
  | Activity.Program (ch, n) -> Printf.sprintf "PC %03d   CH %02d" n ch
  | Start -> "START"
  | Continue -> "CONTINUE"
  | Stop -> "STOP"

type state =
  { mutable routes : Plan.routes
  ; mutable history : (int, Activity.t list, Int.comparator_witness) Map.t
  ; mutable log : (string * level * string) list
  ; mutable offset : int
  ; mutable command : string option
  }

let log t level s =
  let tm = Unix.localtime (Unix.time ()) in
  let time = Printf.sprintf "%02d:%02d:%02d" tm.tm_hour tm.tm_min tm.tm_sec in
  t.log <- (time, level, s) :: List.take t.log 99

let create () =
  { routes = []; history = Map.empty (module Int); log = []; offset = 0; command = None }

let warn t e = log t Warning (Error.to_string_hum e)

let source_name routes id =
  List.find_map routes ~f:(fun ((edge : Plan.edge), state) ->
    Option.filter (source state) ~f:(Int.equal id) |> Option.map ~f:(fun _ -> edge.source))
  |> Option.value ~default:"?"

let log_events t (id, frame) =
  if not (List.is_empty frame.Activity.recent)
  then (
    let name = source_name t.routes id in
    List.iter (List.rev frame.recent) ~f:(fun event ->
      log t Midi_event (message event ^ "   " ^ name)))

let append history (id, frame) =
  let previous = Map.find history id |> Option.value ~default:[] in
  id, frame :: List.take previous 9

let sample t frames =
  List.iter frames ~f:(log_events t);
  t.history <- Map.of_alist_exn (module Int) (List.map frames ~f:(append t.history))

let log_edge t style prefix (edge : Plan.edge) =
  log t style (prefix ^ edge.source ^ " → " ^ edge.destination)

let log_change t (edge, status) =
  let previous = List.Assoc.find t.routes edge ~equal:Plan.equal_edge in
  if not (Option.equal Route.equal_availability previous (Some status))
  then (
    match status with
    | Route.Ready _ -> log_edge t Connected "+ " edge
    | _ -> log_edge t Warning "○ " edge)

let update_routes t routes =
  List.iter routes ~f:(log_change t);
  List.iter t.routes ~f:(fun (edge, _) ->
    if not (List.Assoc.mem routes edge ~equal:Plan.equal_edge)
    then log_edge t Info "− " edge);
  t.routes <- routes;
  t.offset <- 0
