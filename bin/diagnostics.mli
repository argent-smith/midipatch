(** Optional runtime diagnostics shared by the router and stress monitor. *)

type t

(** [with_probe ~sleep enabled run] starts runtime event collection and
    samples dispatch lateness on the calling domain for the duration of
    [run]. The CLI process owns the event file until exit. *)
val with_probe : sleep:(float -> unit) -> bool -> (unit -> 'a) -> 'a

(** [with_trace ~sleep ~clock pid run] opens an external cursor when [pid]
    is present. [clock] supplies milliseconds on the packet time base. *)
val with_trace
  :  sleep:(float -> unit)
  -> clock:(unit -> float)
  -> int option
  -> (t option -> 'a)
  -> 'a

(** Print completed runtime spans intersecting the largest positional
    delays. Pairs contain input and return times in milliseconds. *)
val report : t -> start:float -> stop:float -> (float * float) list -> unit

(** [Prepare] constructs the image. [Present] includes Notty encoding,
    terminal output and flushing. *)
type stage =
  | Prepare
  | Present

(** Record elapsed time only when the routing probe is active. *)
val time : stage -> (unit -> 'a) -> 'a
