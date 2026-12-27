(** Ordered routing intentions independent of the current MIDI topology. *)

open Base

(** One directed connection between display names after alias expansion. *)
type edge =
  { source : string (** Exact name of a readable endpoint. *)
  ; destination : string (** Exact name of a writable endpoint. *)
  }
[@@deriving compare, equal, sexp_of]

(** Nonempty, duplicate-free, acyclic sequence of edges. *)
type t

(** One availability result per edge, in configuration order. *)
type routes = (edge * Route.availability) list [@@deriving equal, sexp_of]

(** [acyclic edges] checks for directed cycles, including self-loops. Accepts
    repeated edges so a router can check the union of live and proposed connections. *)
val acyclic : edge list -> unit Or_error.t

(** [create edges] validates the graph and preserves its order. Empty lists, repeated
    edges and cycles are errors. *)
val create : edge list -> t Or_error.t

(** [edges plan] returns the original validated sequence. *)
val edges : t -> edge list

(** [resolve plan ~sources ~destinations] matches names separately in each direction.
    Missing ports produce availability states. Ambiguous names referenced by the plan
    fail the entire query. *)
val resolve
  :  t
  -> sources:(string * Endpoint.Source.t) list
  -> destinations:(string * Endpoint.Destination.t) list
  -> routes Or_error.t
