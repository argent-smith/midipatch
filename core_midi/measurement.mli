open Base

type backend =
  | System_thru
  | Ocaml_callback
[@@deriving enumerate, sexp_of]

val with_probe
  :  sleep:(float -> unit)
  -> backend
  -> ((int -> float Or_error.t) -> 'a Or_error.t)
  -> 'a Or_error.t
