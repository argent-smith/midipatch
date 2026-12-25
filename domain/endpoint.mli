open Base

module type Id = sig
  type t [@@deriving compare, equal, sexp_of]

  val of_int : int -> t
  val to_int : t -> int
end

module Source : Id
module Destination : Id

type 'a index

val index : (string * 'a) list -> 'a index
val find : 'a index -> string -> 'a option Or_error.t
