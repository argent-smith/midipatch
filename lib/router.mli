(** Event-driven reconciliation of a validated plan with live connections. Port
    queries and backend commands are supplied separately. *)

open Base
open Patch_domain

(** Backend operations. A successful [connect] transfers one handle to the router. A
    failed [disconnect] leaves that handle owned and eligible for retry. Keep both
    operations synchronous and report failures through their results. *)
type 'a commands =
  { connect : Route.t -> 'a Or_error.t (** Acquire a handle for a new concrete pair. *)
  ; disconnect : 'a -> unit Or_error.t
    (** Release an owned handle. On failure it may be presented again. *)
  }

(** A control decision returned by the event source. *)
type event =
  | Idle (** Retry failed reconciliation. A healthy router skips enumeration. *)
  | Changed (** Refresh availability for the current plan. *)
  | Reload of Plan.t Or_error.t
  (** Try a replacement plan. If loading failed, warn and refresh the previous plan. *)
  | Stop (** Leave the loop and release all owned handles. *)

(** [serve ~snapshot ~commands ~initial ~wait ~report ~warn] reconciles [initial]
    before waiting. [snapshot] must query both directions without changing
    connections. [report] receives the first resolved plan and subsequent
    availability changes. [warn] receives recoverable errors.

    New connections are opened before obsolete ones are closed. The union must remain
    acyclic. A failed acquisition rolls back its own additions. A failed query
    preserves existing connections.

    Startup and shutdown errors are returned to the caller. Exceptions from [wait] or
    [report], including cancellation, unwind through cleanup. A failed release
    remains eligible for a final retry. *)
val serve
  :  snapshot:(Plan.t -> Plan.routes Or_error.t)
  -> commands:'a commands
  -> initial:Plan.t
  -> wait:(unit -> event)
  -> report:(Plan.routes -> unit)
  -> warn:(Error.t -> unit)
  -> unit Or_error.t
