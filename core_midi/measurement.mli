(** Round-trip probes between temporary virtual endpoints on this Mac. *)

open Base

(** [System_thru] delegates forwarding to CoreMIDI. [Ocaml_callback] uses the
    monitored packet relay. *)
type backend =
  | System_thru (** Temporary native Thru connection between virtual endpoints. *)
  | Ocaml_callback (** Forward through the monitored OCaml relay. *)
[@@deriving enumerate, sexp_of]

(** [with_probe ~sleep backend f] gives [f] a sequential probe function. Pass
    distinct indices from 0 to 500. Each probe injects a control change and measures
    microseconds to the first matching callback. [sleep] takes seconds. Waiting fails
    after 500 one-millisecond sleeps without a match. The route and client are
    released when [f] finishes or raises. *)
val with_probe
  :  sleep:(float -> unit)
  -> backend
  -> ((int -> float Or_error.t) -> 'a Or_error.t)
  -> 'a Or_error.t
