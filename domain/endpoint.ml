(** Separate source and destination types at the boundary with integer handles. *)

open Base

module type Id = sig
  type t [@@deriving compare, equal, sexp_of]

  val of_int : int -> t
  val to_int : t -> int
end

(* Each application hides the integer representation behind a fresh abstract type.
   This prevents accidentally reversing an endpoint pair. *)
module Id () : Id = struct
  type t = int [@@deriving compare, equal, sexp_of]

  let of_int = Fn.id
  let to_int = Fn.id
end

module Source = Id ()
module Destination = Id ()

type 'a index = 'a list Map.M(String).t

(* Preserve collisions until lookup. Unrelated duplicate names should not prevent a
   plan from resolving. *)
let index ports = Map.of_alist_multi (module String) ports

let find index name =
  match Map.find_multi index name with
  | [] -> Ok None
  | [ id ] -> Ok (Some id)
  | _ -> Or_error.error_string (Locale.(render ambiguous) ~name ())
