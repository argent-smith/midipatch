open Base
open Patch_domain

type t
type connection

type ports =
  { sources : (string * Endpoint.Source.t) list
  ; destinations : (string * Endpoint.Destination.t) list
  }

val with_client : (t -> 'a Or_error.t Lwt.t) -> 'a Or_error.t Lwt.t
val with_watcher : (t -> 'a Or_error.t Lwt.t) -> 'a Or_error.t Lwt.t
val changed : t -> bool
val ports : t -> ports Or_error.t
val connect : t -> Route.t -> connection Or_error.t
val disconnect : t -> connection -> unit Or_error.t

type relay

val relay : t -> monitor:bool -> relay Or_error.t
val forward : relay -> Route.t -> Route.t Or_error.t
val remove : relay -> Route.t -> unit Or_error.t
val drain : relay -> (int * Activity.t) list Or_error.t
