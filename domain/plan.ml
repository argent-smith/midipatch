(** Validate the named graph before resolving a particular snapshot. *)

open Base
open Or_error.Monad_infix

type edge =
  { source : string
  ; destination : string
  }
[@@deriving compare, equal, sexp_of]

type t = edge list
type routes = (edge * Route.availability) list [@@deriving equal, sexp_of]

(* The current path detects back edges. The shared seen set records completed
   vertices so convergent paths in a fan-out graph remain legal. *)
let acyclic edges =
  let graph =
    Map.of_alist_multi
      (module String)
      (List.map edges ~f:(fun e -> e.source, e.destination))
  in
  let rec visit path seen name =
    if Set.mem path name
    then Or_error.error_string (Locale.(render cycle) ~name ())
    else if Set.mem seen name
    then Ok seen
    else
      List.fold_result
        (Map.find_multi graph name)
        ~init:seen
        ~f:(visit (Set.add path name))
      >>| fun seen -> Set.add seen name
  in
  let empty = Set.empty (module String) in
  List.fold_result (Map.keys graph) ~init:empty ~f:(visit empty) >>| fun _ -> ()

(* Repeated pairs are checked after aliases have been expanded. Keep the input list
   intact for reporting in configuration order. *)
let create edges =
  if List.is_empty edges
  then Or_error.error_string Locale.(get no_routes)
  else if List.contains_dup edges ~compare:compare_edge
  then Or_error.error_string Locale.(get duplicate_route)
  else acyclic edges >>| fun () -> edges

let edges = Fn.id

(* Index each side once per snapshot. Independent lookups retain diagnostics for both
   ends of a broken route. *)
let resolve plan ~sources ~destinations =
  let src = Endpoint.index sources
  and dst = Endpoint.index destinations in
  List.map plan ~f:(fun e ->
    Or_error.map2
      (Endpoint.find src e.source)
      (Endpoint.find dst e.destination)
      ~f:(fun s d -> e, Route.availability s d))
  |> Or_error.combine_errors
