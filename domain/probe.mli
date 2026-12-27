(** Distinct payloads for virtual loopback measurements. *)

(** [message index] encodes a channel 1 control change. Use indices 0 through 500.
    The controller advances from 20 to 23 in blocks of 128 and the value is the
    remainder. Index 0 is the warm-up probe. *)
val message : int -> string
