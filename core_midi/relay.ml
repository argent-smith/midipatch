open Base
open Patch_domain

type feed =
  { destinations : int list
  ; activity : Activity.t Atomic.t option
  }

type t =
  { feeds : (int, feed, Int.comparator_witness) Map.t Atomic.t
  ; attach : int -> unit
  ; detach : int -> unit
  ; failure : Error.t option Atomic.t
  ; monitor : bool
  }

let rec push feed bytes =
  let old = Atomic.get feed in
  if not (Atomic.compare_and_set feed old (Activity.add old bytes)) then push feed bytes

let forward send failure packets feed =
  List.iter feed.destinations ~f:(fun destination ->
    let code = send destination packets in
    if code <> 0
    then Atomic.set failure (Some (Error.createf "MIDISend %d (%d)" destination code)));
  Option.iter feed.activity ~f:(fun activity ->
    Packet.iter packets ~f:(fun _ bytes -> push activity bytes))

let receive feeds failure send packets _ context =
  try
    let id = Stdlib.Nativeint.to_int (Ctypes.raw_address_of_ptr context) in
    Option.iter (Map.find (Atomic.get feeds) id) ~f:(forward send failure packets)
  with
  | exn -> Atomic.set failure (Some (Error.of_exn exn))

let create (t : Session.t) ~monitor =
  let module B = (val t.api) in
  let open Ctypes in
  let feeds = Atomic.make (Map.empty (module Int))
  and failure = Atomic.make None in
  let output = B.endpoint t.client "midipatch output" B.make_out in
  let callback = t.retain (receive feeds failure (B.send output)) in
  let port =
    B.endpoint t.client "midipatch input" (fun c n -> B.make_in c n callback null)
  in
  (* The refCon is an opaque endpoint tag, never dereferenced. *)
  let attach id =
    B.check
      "MIDIPortConnectSource"
      (B.attach port id (ptr_of_raw_address (Stdlib.Nativeint.of_int id)))
  in
  let detach id =
    let status = B.detach port id in
    if not (status = -50 && B.source_gone id)
    then B.check "MIDIPortDisconnectSource" status
  in
  { feeds; attach; detach; failure; monitor }

let subscribe t source destination =
  let activity = if t.monitor then Some (Atomic.make Activity.empty) else None in
  t.attach source;
  { destinations = [ destination ]; activity }

(* Only the router writes the map. Each callback reads one immutable snapshot. *)
let connect t source destination =
  let feeds = Atomic.get t.feeds in
  let feed =
    match Map.find feeds source with
    | None -> subscribe t source destination
    | Some feed -> { feed with destinations = feed.destinations @ [ destination ] }
  in
  Atomic.set t.feeds (Map.set feeds ~key:source ~data:feed)

let disconnect t source destination =
  let feeds = Atomic.get t.feeds in
  let feed = Map.find_exn feeds source in
  let destinations = List.filter feed.destinations ~f:(fun id -> id <> destination) in
  let next =
    if List.is_empty destinations
    then (
      t.detach source;
      Map.remove feeds source)
    else Map.set feeds ~key:source ~data:{ feed with destinations }
  in
  Atomic.set t.feeds next

let drain t =
  match Atomic.exchange t.failure None with
  | Some e -> Error e
  | None ->
    Ok
      (Map.to_alist (Atomic.get t.feeds)
       |> List.filter_map ~f:(fun (id, feed) ->
         Option.map feed.activity ~f:(fun a -> id, Atomic.exchange a Activity.empty)))
