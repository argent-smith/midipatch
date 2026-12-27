(** Encode the probe sequence in two seven-bit fields. Comparing the complete payload
    lets the receiver ignore a late reply to an earlier probe. *)

open Base

let message index =
  Printf.sprintf
    "%c%c%c"
    '\xb0'
    (Char.of_int_exn (20 + (index / 128)))
    (Char.of_int_exn (index % 128))
