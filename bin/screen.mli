(** A frame of non-overlapping Notty fields in terminal cell coordinates. *)
type t

(** Allocate a blank frame for the current terminal dimensions. *)
val create : int * int -> t

(** Add a single-row field before publishing the frame. *)
val put : t -> int -> int -> Notty.image -> unit

(** Encode a single update. An unchanged frame yields an empty string. *)
val diff : t option -> t -> string
