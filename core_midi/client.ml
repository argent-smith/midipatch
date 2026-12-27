(** Typed facade over the native session. Keep integer conversions at the boundary
    and expose recoverable native failures as results. *)

open Base
open Patch_domain

type connection = Connection of int

type ports =
  { sources : (string * Endpoint.Source.t) list
  ; destinations : (string * Endpoint.Destination.t) list
  }

type t = Session.t

let with_client f = Session.with_session f
let with_watcher f = Session.with_session ~watch:true f
let changed (client : t) = client.changed ()

(* Pump notifications before collecting display names so a rescan sees pending
   endpoint changes. *)
let ports (t : t) =
  let module B = (val t.api) in
  let snapshot () =
    B.poll_changes ();
    { sources = List.map (B.sources ()) ~f:(fun (s, id) -> s, Endpoint.Source.of_int id)
    ; destinations =
        List.map (B.destinations ()) ~f:(fun (s, id) -> s, Endpoint.Destination.of_int id)
    }
  in
  (* An endpoint may disappear between enumeration and property lookup. Retry the
     whole snapshot once. Never publish a partial port list. *)
  Or_error.try_with (fun () ->
    try snapshot () with
    | Failure _ -> snapshot ())

(* Wrap the native Thru identifier to keep it distinct from an endpoint reference. *)
let connect (t : t) (r : Route.t) =
  let module B = (val t.api) in
  Or_error.try_with (fun () ->
    Connection
      (B.connect
         (Endpoint.Source.to_int r.source)
         (Endpoint.Destination.to_int r.destination)))

let disconnect (t : t) (Connection id) =
  let module B = (val t.api) in
  Or_error.try_with (fun () -> B.disconnect id)

type relay = Relay.t

let relay client ~monitor = Or_error.try_with (fun () -> Relay.create client ~monitor)

(* Unwrap the typed pair only for the duration of a relay operation. *)
let change f (r : Route.t) =
  f (Endpoint.Source.to_int r.source) (Endpoint.Destination.to_int r.destination)

let forward relay route =
  Or_error.try_with (fun () ->
    change (Relay.connect relay) route;
    route)

let remove relay route =
  Or_error.try_with (fun () -> change (Relay.disconnect relay) route)

let drain = Relay.drain
