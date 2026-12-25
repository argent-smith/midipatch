open Base
open Endpoint

type t =
  { source : Source.t
  ; destination : Destination.t
  }
[@@deriving compare, equal, sexp_of]

include Comparator.S with type t := t

type availability =
  | Ready of t
  | Missing_source
  | Missing_destination
  | Missing_both
[@@deriving equal, sexp_of]

val availability : Source.t option -> Destination.t option -> availability
