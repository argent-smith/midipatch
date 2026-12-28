(** Six MIDI Clock pulses per step, with an event-driven fallback. *)

(** Source reference and one-based channel. *)
type lane = int * int

(** Last event of each kind per step. Note velocity zero means off. *)
type cell =
  { note : (int * int) option
  ; control : (int * int) option
  ; program : int option
  }

type row = (lane * cell) list

(** Maximum number of retained steps, including the current one. *)
val capacity : int

(** At most 1024 rows, newest first. *)
type t = private
  { rows : row list
  ; step : int
  ; master : int option
  ; pulses : int
  ; times : float list
  ; idle : int
  ; overflow : bool
  }

val empty : t
val sample : t -> sources:int list -> (int * Activity.t) list -> t
val lanes : t -> lane list
val cell : row -> lane -> cell

(** Estimate from 24 intervals of the selected input. *)
val bpm : t -> float option
