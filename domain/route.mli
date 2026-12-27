(** Concrete endpoint pairs and the result of resolving a named edge. *)

open Base
open Endpoint

(** A directional route key. A change to either reference identifies a different
    connection. *)
type t =
  { source : Source.t (** Readable native endpoint. *)
  ; destination : Destination.t (** Writable native endpoint. *)
  }
[@@deriving compare, equal, sexp_of]

(** Ordering by source, then destination, for maps of live resources. *)
include Comparator.S with type t := t

(** [Ready route] carries both references. The other cases identify which side of a
    configured edge is offline. *)
type availability =
  | Ready of t (** Both names resolve uniquely. *)
  | Missing_source (** Only the destination is present. *)
  | Missing_destination (** Only the source is present. *)
  | Missing_both (** Neither endpoint is present. *)
[@@deriving equal, sexp_of]

(** [availability source destination] classifies two independent optional lookups.
    Ambiguity must be handled before calling this function. *)
val availability : Source.t option -> Destination.t option -> availability
