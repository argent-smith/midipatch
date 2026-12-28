(** A shared, immutable display history. Only one input advances the grid,
    even when the same Clock returns on several ports. *)
open Base

open Activity

type lane = int * int [@@deriving compare, equal]

type cell =
  { note : (int * int) option
  ; control : (int * int) option
  ; program : int option
  }

type row = (lane * cell) list

type t =
  { rows : row list
  ; step : int
  ; master : int option
  ; pulses : int
  ; times : float list
  ; idle : int
  ; overflow : bool
  }

let empty =
  { rows = [ [] ]
  ; step = 0
  ; master = None
  ; pulses = 0
  ; times = []
  ; idle = 0
  ; overflow = false
  }

let blank = { note = None; control = None; program = None }
let capacity = 1024
let advance t = { t with step = t.step + 1; rows = [] :: List.take t.rows (capacity - 1) }

let bpm t =
  match t.times with
  | latest :: _ when List.length t.times = 25 ->
    let elapsed = latest -. List.last_exn t.times in
    if Float.(elapsed > 0.) then Some (60000. /. elapsed) else None
  | _ -> None

let cell row lane =
  List.Assoc.find row lane ~equal:equal_lane |> Option.value ~default:blank

let lanes t =
  List.concat_map t.rows ~f:(List.map ~f:fst) |> List.dedup_and_sort ~compare:compare_lane

let update t key f =
  let row = List.hd_exn t.rows in
  let next = List.Assoc.add row key (f (cell row key)) ~equal:equal_lane in
  { t with rows = next :: List.tl_exn t.rows }

let pulse t at =
  let t = if t.pulses > 0 && t.pulses % 6 = 0 then advance t else t in
  { t with pulses = t.pulses + 1; times = at :: List.take t.times 24 }

let apply t (id, { at; detail }) =
  let channel ch = update t (id, ch) in
  let selected = Option.equal Int.equal t.master (Some id) in
  match detail with
  | Pulse when selected -> pulse t at
  | Transport Start when selected ->
    { empty with master = t.master; overflow = t.overflow }
  | Transport (Program (ch, n)) -> channel ch (fun c -> { c with program = Some n })
  | Note (ch, n, v) -> channel ch (fun c -> { c with note = Some (n, v) })
  | Control (ch, cc, v) -> channel ch (fun c -> { c with control = Some (cc, v) })
  | Pulse | Transport _ -> t

(** A returned clock can lag a frame boundary. Keep the current master
    through short gaps and relinquish it after five silent samples. *)
let select t sources frames =
  let ticking id = List.exists frames ~f:(fun (key, a) -> key = id && a.clocks > 0) in
  let idle = if Option.exists t.master ~f:ticking then 0 else t.idle + 1 in
  let master =
    match t.master with
    | Some id when List.mem sources id ~equal:Int.equal && idle < 5 -> t.master
    | _ -> List.find sources ~f:ticking
  in
  if Option.equal Int.equal master t.master
  then { t with idle }
  else { t with master; times = []; pulses = 0; idle = 0 }

let sample t ~sources frames =
  let t = select t sources frames in
  let events =
    List.concat_map frames ~f:(fun (id, a) -> List.rev_map a.trace ~f:(fun e -> id, e))
    |> List.stable_sort ~compare:(fun (_, a) (_, b) -> Float.compare a.at b.at)
  in
  let t =
    if
      Option.is_none t.master
      && (not (List.is_empty events))
      && not (List.is_empty (List.hd_exn t.rows))
    then advance t
    else t
  in
  let overflow = List.exists frames ~f:(fun (_, a) -> a.seen > 256) in
  List.fold events ~init:{ t with overflow } ~f:apply
