open Base

type edge =
  { source : string
  ; destination : string
  }
[@@deriving compare, equal, sexp_of]

type t
type routes = (edge * Route.availability) list [@@deriving equal, sexp_of]

val acyclic : edge list -> unit Or_error.t
val create : edge list -> t Or_error.t
val edges : t -> edge list

val resolve
  :  t
  -> sources:(string * Endpoint.Source.t) list
  -> destinations:(string * Endpoint.Destination.t) list
  -> routes Or_error.t
