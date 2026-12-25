open Base

type 'a active = 'a Map.M(Route).t

type delta =
  { add : (Route.t * Plan.edge) list
  ; remove : Route.t list
  }

let empty = Map.empty (module Route)

let diff active routes =
  let desired =
    List.filter_map routes ~f:(function
      | edge, Route.Ready route -> Some (route, edge)
      | _ -> None)
    |> Map.of_alist_reduce (module Route) ~f:(fun first _ -> first)
  in
  let add =
    Map.filter_keys desired ~f:(fun key -> not (Map.mem active key)) |> Map.to_alist
  in
  let remove = Map.keys active |> List.filter ~f:(fun key -> not (Map.mem desired key)) in
  { add; remove }
;;
