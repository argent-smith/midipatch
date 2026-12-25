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

val serve
  :  'a backend
  -> initial:Plan.t
  -> wait:(unit -> event Lwt.t)
  -> report:(Plan.routes -> unit)
  -> warn:(Error.t -> unit)
  -> unit Or_error.t Lwt.t
