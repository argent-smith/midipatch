open Base
open Patch_domain

type 'a commands =
  { connect : Route.t -> 'a Or_error.t
  ; disconnect : 'a -> unit Or_error.t
  }

type event =
  | Idle
  | Changed
  | Reload of Plan.t Or_error.t
  | Stop

open Or_error.Monad_infix

type 'a state =
  { plan : Plan.t
  ; routes : Plan.routes
  ; active : (Plan.edge * 'a) Reconcile.active
  }

let prepare ~snapshot state plan =
  Or_error.try_with_join (fun () -> snapshot plan)
  >>= fun routes ->
  let live = Map.data state.active |> List.map ~f:fst in
  Plan.acyclic (live @ Plan.edges plan)
  >>| fun () -> routes, Reconcile.diff state.active routes

(* Retain the handle if cleanup fails so we can retry. *)
let release commands active keys =
  List.fold keys ~init:(active, []) ~f:(fun ((remaining, errors) as acc) key ->
    Option.value_map (Map.find remaining key) ~default:acc ~f:(fun (_, handle) ->
      Or_error.try_with_join (fun () -> commands.disconnect handle)
      |> Stdlib.Result.fold
           ~ok:(fun () -> Map.remove remaining key, errors)
           ~error:(fun e -> remaining, e :: errors)))

let apply commands state plan (routes, { Reconcile.add; remove }) =
  let acquire (active, added) (key, edge) =
    Or_error.try_with_join (fun () -> commands.connect key)
    |> Result.map_error ~f:(fun e -> active, added, e)
    |> Result.map ~f:(fun handle ->
      Map.set active ~key ~data:(edge, handle), key :: added)
  in
  List.fold_result add ~init:(state.active, []) ~f:acquire
  |> Stdlib.Result.fold
       ~ok:(fun (active, _) ->
         let active, errors = release commands active remove in
         ( { active; routes; plan }
         , Or_error.combine_errors_unit (List.map errors ~f:Result.fail) ))
       ~error:(fun (active, added, e) ->
         let active, errors = release commands active added in
         { state with active }, Error (Error.of_list (e :: errors)))

let rec next_plan ~wait ~retry ~warn current =
  let open Lwt.Infix in
  wait ()
  >>= function
  | Stop -> Lwt.return_none
  | Idle when not retry -> next_plan ~wait ~retry ~warn current
  | Idle | Changed -> Lwt.return_some current
  | Reload candidate ->
    Result.iter_error candidate ~f:warn;
    Lwt.return_some (Stdlib.Result.value candidate ~default:current)

let serve ~snapshot ~commands ~initial ~wait ~report ~warn =
  (* Only the live resource log survives Lwt cancellation. *)
  let owned = ref Reconcile.empty in
  let cleanup () =
    let active, errors = release commands !owned (Map.keys !owned) in
    owned := active;
    errors
  in
  let rec loop state plan first =
    let next, result =
      prepare ~snapshot state plan
      |> Stdlib.Result.fold ~ok:(apply commands state plan) ~error:(fun e ->
        state, Error e)
    in
    owned := next.active;
    let proceed () =
      if first || not (Plan.equal_routes state.routes next.routes) then report next.routes;
      let open Lwt.Infix in
      next_plan ~wait ~retry:(Result.is_error result) ~warn next.plan
      >>= function
      | None -> Lwt_result.return ()
      | Some plan -> loop next plan false
    in
    Stdlib.Result.fold result ~ok:proceed ~error:(fun e ->
      if first
      then Lwt_result.fail e
      else (
        warn e;
        proceed ()))
  in
  let start = { plan = initial; routes = []; active = Reconcile.empty } in
  Lwt.finalize
    (fun () ->
       Lwt.map
         (fun result ->
            Or_error.combine_errors_unit (result :: List.map (cleanup ()) ~f:Result.fail))
         (loop start initial true))
    (fun () ->
       List.iter (cleanup ()) ~f:warn;
       Lwt.return_unit)
