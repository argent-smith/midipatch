(** Keep one ordering for concrete endpoint pairs across all routing maps. *)

open Base
open Endpoint

(* Derive comparison on the record before constructing its comparator witness. *)
module T = struct
  type t =
    { source : Source.t
    ; destination : Destination.t
    }
  [@@deriving compare, equal, sexp_of]
end

include T
include Comparator.Make (T)

type availability =
  | Ready of t
  | Missing_source
  | Missing_destination
  | Missing_both
[@@deriving equal, sexp_of]

(* Combine both missing-side errors into a single display state. Only the successful
   branch can construct a usable pair. *)
let availability src dst =
  Result.combine
    (Result.of_option src ~error:Missing_source)
    (Result.of_option dst ~error:Missing_destination)
    ~ok:(fun source destination -> { source; destination })
    ~err:(fun _ _ -> Missing_both)
  |> Stdlib.Result.fold ~ok:(fun route -> Ready route) ~error:Fn.id
