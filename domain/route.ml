open Base
open Endpoint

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

let availability src dst =
  match src, dst with
  | Some source, Some destination -> Ready { source; destination }
  | None, None -> Missing_both
  | None, _ -> Missing_source
  | _, None -> Missing_destination
;;
