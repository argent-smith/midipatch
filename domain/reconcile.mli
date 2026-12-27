(** Pure comparison of owned connections with a resolved plan. *)

open Base

(** Backend resources indexed by concrete source and destination pairs. *)
type 'a active = 'a Map.M(Route).t

(** [add] pairs each new route with its originating edge. [remove] lists obsolete
    route keys. Both lists follow route comparison order. *)
type delta =
  { add : (Route.t * Plan.edge) list
    (** Absent pairs and the named edges used to check transient cycles. *)
  ; remove : Route.t list (** Owned pairs that are no longer ready or requested. *)
  }

(** The initial state before any resources have been acquired. *)
val empty : 'a active

(** [diff active routes] compares only ready routes with [active]. Repeated concrete
    pairs use the first edge. An unavailable route no longer keeps its old handle
    alive. *)
val diff : 'a active -> Plan.routes -> delta
