open Base
open Patch_domain

type connection = Connection of int

type ports =
  { sources : (string * Endpoint.Source.t) list
  ; destinations : (string * Endpoint.Destination.t) list
  }

type t = Session.t

let with_client = Session.with_session

let ports (t : t) =
  let module B = (val t.api) in
  Or_error.try_with (fun () ->
    { sources = List.map (B.sources ()) ~f:(fun (s, id) -> s, Endpoint.Source.of_int id)
    ; destinations =
        List.map (B.destinations ()) ~f:(fun (s, id) -> s, Endpoint.Destination.of_int id)
    })
;;

let connect (t : t) (r : Route.t) =
  let module B = (val t.api) in
  Or_error.try_with (fun () ->
    Connection
      (B.connect
         (Endpoint.Source.to_int r.source)
         (Endpoint.Destination.to_int r.destination)))
;;

let disconnect (t : t) (Connection id) =
  let module B = (val t.api) in
  Or_error.try_with (fun () -> B.disconnect id)
;;
