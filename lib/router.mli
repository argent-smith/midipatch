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

val serve
  :  snapshot:(Plan.t -> Plan.routes Or_error.t)
  -> commands:'a commands
  -> initial:Plan.t
  -> wait:(unit -> event Lwt.t)
  -> report:(Plan.routes -> unit)
  -> warn:(Error.t -> unit)
  -> unit Or_error.t Lwt.t
