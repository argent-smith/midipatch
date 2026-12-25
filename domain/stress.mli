open Base

type event =
  | Clock
  | Program of int
  | Control of int

type sample =
  { at : float
  ; event : event
  }

type report =
  { pulses : int
  ; bpm : float
  ; latency : Statistics.t
  ; jitter : Statistics.t
  }

val message : int -> string
val decode : at:float -> string -> sample list
val validate : baseline:int -> duration:int -> rate:int -> unit Or_error.t
val route : Plan.t -> Plan.edge Or_error.t
val clocks : sample list -> float list
val programs : channel:int -> sample list -> float list
val responses : float list -> float list -> Statistics.t Or_error.t
val check_controls : sent:int -> sample list -> unit Or_error.t
val analyze : start:float -> stop:float -> float list -> float list -> report Or_error.t
