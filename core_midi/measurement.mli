open Base

type backend =
  | System_thru
  | Ocaml_callback
[@@deriving enumerate, sexp_of]

val with_probe
  :  backend
  -> ((int -> float Or_error.t Lwt.t) -> 'a Or_error.t Lwt.t)
  -> 'a Or_error.t Lwt.t
