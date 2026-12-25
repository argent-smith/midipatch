open Base

type 'a active = 'a Map.M(Route).t

type delta =
  { add : (Route.t * Plan.edge) list
  ; remove : Route.t list
  }

val empty : 'a active
val diff : 'a active -> Plan.routes -> delta
