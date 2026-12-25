open Base
open Patch_domain

type 'a backend =
  { snapshot : Plan.t -> Plan.routes Or_error.t
  ; connect : Route.t -> 'a Or_error.t
  ; disconnect : 'a -> unit Or_error.t
  }

type event =
  | Tick
  | Reload of Plan.t Or_error.t
  | Stop

open Or_error.Monad_infix

type 'a state =
  { plan : Plan.t
  ; routes : Plan.routes
  ; active : (Plan.edge * 'a) Reconcile.active
  }

let attempt f = Or_error.try_with f >>= Fn.id

(* При отказе освобождения сохраняем дескриптор для повторной попытки. *)
let release backend active keys =
  List.fold keys ~init:(active, []) ~f:(fun (remaining, errors) key ->
    match Map.find remaining key with
    | None -> remaining, errors
    | Some (_, handle) ->
      (match attempt (fun () -> backend.disconnect handle) with
       | Ok () -> Map.remove remaining key, errors
       | Error e -> remaining, e :: errors))
;;

let transition backend state plan =
  let prepare =
    attempt (fun () -> backend.snapshot plan)
    >>= fun routes ->
    let live = Map.data state.active |> List.map ~f:fst in
    Plan.acyclic (live @ Plan.edges plan)
    >>| fun () ->
    let changes = Reconcile.diff state.active routes in
    routes, changes
  in
  match prepare with
  | Error e -> state, Error e
  | Ok (routes, changes) ->
    let rec acquire active added = function
      | [] ->
        let active, errors = release backend active changes.remove in
        ( { active; routes; plan }
        , (match errors with
           | [] -> Ok ()
           | _ -> Error (Error.of_list errors)) )
      | (key, edge) :: rest ->
        (match attempt (fun () -> backend.connect key) with
         | Ok handle ->
           acquire (Map.set active ~key ~data:(edge, handle)) (key :: added) rest
         | Error e ->
           let active, errors = release backend active added in
           { state with active }, Error (Error.of_list (e :: errors)))
    in
    acquire state.active [] changes.add
;;

let serve backend ~initial ~wait ~report ~warn =
  (* Только журнал живых ресурсов переживает отмену Lwt. *)
  let owned = ref Reconcile.empty in
  let cleanup () =
    let active, errors = release backend !owned (Map.keys !owned) in
    owned := active;
    errors
  in
  let rec loop state plan first =
    let next, result = transition backend state plan in
    owned := next.active;
    match result with
    | Error error when first -> Lwt.return (Error error)
    | _ ->
      Result.iter_error result ~f:warn;
      if first || not (Plan.equal_routes state.routes next.routes) then report next.routes;
      let open Lwt.Infix in
      wait ()
      >>= (function
       | Stop -> Lwt_result.return ()
       | Tick -> loop next next.plan false
       | Reload (Error e) ->
         warn e;
         loop next next.plan false
       | Reload (Ok candidate) -> loop next candidate false)
  in
  let start = { plan = initial; routes = []; active = Reconcile.empty } in
  Lwt.finalize
    (fun () ->
       Lwt.map
         (fun result ->
            match cleanup () with
            | [] -> result
            | errors ->
              Error
                (Error.of_list
                   (Result.error result |> Option.to_list |> fun es -> es @ errors)))
         (loop start initial true))
    (fun () ->
       List.iter (cleanup ()) ~f:warn;
       Lwt.return_unit)
;;
