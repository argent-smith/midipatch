type event =
  | Program of int * int
  | Start
  | Continue
  | Stop
[@@deriving equal]

type t =
  { notes : int
  ; controls : int
  ; programs : int
  ; clocks : int
  ; other : int
  ; recent : event list
  }
[@@deriving equal]

val empty : t
val add : t -> string -> t
