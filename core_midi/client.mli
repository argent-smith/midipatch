open Base
open Patch_domain

type t
type connection

type ports =
  { sources : (string * Endpoint.Source.t) list
  ; destinations : (string * Endpoint.Destination.t) list
  }

val with_client : (t -> 'a Or_error.t Lwt.t) -> 'a Or_error.t Lwt.t
val ports : t -> ports Or_error.t
val connect : t -> Route.t -> connection Or_error.t
val disconnect : t -> connection -> unit Or_error.t

type monitor

val monitor : t -> monitor Or_error.t
val watch : monitor -> Plan.routes -> unit Or_error.t
val drain : monitor -> (int * Activity.t) list Or_error.t
