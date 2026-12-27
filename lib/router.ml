(** One writer owns the connection table. Queries describe a candidate transition and
    commands acquire or release its resources. *)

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

(* Keep the accepted plan and its last availability report separate from the handles
   still owned after a partial cleanup. *)
type 'a state =
  { plan : Plan.t
  ; routes : Plan.routes
  ; active : (Plan.edge * 'a) Reconcile.active
  }

(* Opening additions first can briefly create a feedback loop even when both plans
   are individually acyclic. Include every handle still owned in this check. *)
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

(* Record each new handle before trying the next connection. On failure unwind only
   this batch in reverse acquisition order. A removal failure leaves the new plan
   committed. *)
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

(* Consume idle ticks locally while healthy. An invalid reload reports its error but
   still gives the previous plan a fresh snapshot. *)
let rec next_plan ~wait ~retry ~warn current =
  match wait () with
  | Stop -> None
  | Idle when not retry -> next_plan ~wait ~retry ~warn current
  | Idle | Changed -> Some current
  | Reload candidate ->
    Result.iter_error candidate ~f:warn;
    Some (Stdlib.Result.value candidate ~default:current)

(* Publish ownership before calling user-supplied reporting and waiting functions.
   Either can raise. Normal shutdown returns cleanup errors and the finalizer retries
   outstanding handles. *)
let serve ~snapshot ~commands ~initial ~wait ~report ~warn =
  (* Only the live resource log survives fiber cancellation. *)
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
      match next_plan ~wait ~retry:(Result.is_error result) ~warn next.plan with
      | None -> Ok ()
      | Some plan -> loop next plan false
    in
    Stdlib.Result.fold result ~ok:proceed ~error:(fun e ->
      if first
      then Error e
      else (
        warn e;
        proceed ()))
  in
  let start = { plan = initial; routes = []; active = Reconcile.empty } in
  Stdlib.Fun.protect
    (fun () ->
       let result = loop start initial true in
       Or_error.combine_errors_unit (result :: List.map (cleanup ()) ~f:Result.fail))
    ~finally:(fun () -> List.iter (cleanup ()) ~f:warn)
