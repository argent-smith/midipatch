(** Callback-based fan-out. Routing updates have one writer and publish immutable
    maps to foreign readers. *)

open Base
open Patch_domain

(** The ordered destinations of one source share an optional activity accumulator. *)
type feed =
  { destinations : int list (** Native references in delivery order. *)
  ; activity : Activity.t Atomic.t option (** Shared counters, absent in plain mode. *)
  }

(** A relay owns the published map, native subscription operations and a slot for the
    latest callback failure. *)
type t =
  { feeds : (int, feed, Int.comparator_witness) Map.t Atomic.t
    (** Published source table read by the native callback. *)
  ; attach : int -> unit
    (** Subscribe the shared input port to the first route for a source. *)
  ; detach : int -> unit (** Unsubscribe after the last route disappears. *)
  ; failure : Error.t option Atomic.t (** Latest unread send or decoding failure. *)
  ; monitor : bool (** Whether new subscriptions allocate activity counters. *)
  }

(** Retry on a concurrent drain so a packet belongs to either the old or the new
    activity frame. *)
let rec push feed at bytes =
  let old = Atomic.get feed in
  if not (Atomic.compare_and_set feed old (Activity.add ~at old bytes))
  then push feed at bytes

(** Send the original packet list to every destination before copying bytes for
    monitoring. A native send error does not skip the remaining destinations. *)
let forward stamp send failure packets feed =
  List.iter feed.destinations ~f:(fun destination ->
    let code = send destination packets in
    if code <> 0
    then Atomic.set failure (Some (Error.createf "MIDISend %d (%d)" destination code)));
  Option.iter feed.activity ~f:(fun activity ->
    Packet.iter packets ~f:(fun ticks bytes -> push activity (stamp ticks) bytes))

(** Recover the source tag and select its feed from a single snapshot. Ignore
    detached sources and contain all exceptions at the foreign boundary. *)
let receive stamp feeds failure send packets _ context =
  try
    let id = Stdlib.Nativeint.to_int (Ctypes.raw_address_of_ptr context) in
    Option.iter (Map.find (Atomic.get feeds) id) ~f:(forward stamp send failure packets)
  with
  | exn -> Atomic.set failure (Some (Error.of_exn exn))

(** Create one input and one output port. A failed detach with status -50 counts as
    success only when the source has disappeared. *)
let create (t : Session.t) ~monitor =
  let module B = (val t.api) in
  let open Ctypes in
  let feeds = Atomic.make (Map.empty (module Int))
  and failure = Atomic.make None in
  let output = B.endpoint t.client "midipatch output" B.make_out in
  let stamp =
    if monitor
    then (
      let ms, now = Packet.timebase () in
      fun ticks -> if Int64.equal ticks 0L then now () else ms ticks)
    else fun _ -> 0.
  in
  let callback = t.retain (receive stamp feeds failure (B.send output)) in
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

(** Attach once per source. Publish the initial destination only after native
    subscription succeeds. *)
let subscribe t source destination =
  let activity = if t.monitor then Some (Atomic.make Activity.empty) else None in
  t.attach source;
  { destinations = [ destination ]; activity }

(** Append a distinct destination while preserving the activity accumulator across
    fan-out changes. The caller serializes updates and prevents duplicate pairs. *)
let connect t source destination =
  let feeds = Atomic.get t.feeds in
  let feed =
    match Map.find feeds source with
    | None -> subscribe t source destination
    | Some feed -> { feed with destinations = feed.destinations @ [ destination ] }
  in
  Atomic.set t.feeds (Map.set feeds ~key:source ~data:feed)

(** Detach only the last destination. A failed detach leaves the previous map
    available for retry. An in-flight reader may still hold an older snapshot. *)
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

(** Consume a pending failure before exchanging frames. On an error the counters
    remain available for the next successful drain. *)
let drain t =
  match Atomic.exchange t.failure None with
  | Some e -> Error e
  | None ->
    Ok
      (Map.to_alist (Atomic.get t.feeds)
       |> List.filter_map ~f:(fun (id, feed) ->
         Option.map feed.activity ~f:(fun a -> id, Atomic.exchange a Activity.empty)))
