(** Walk a borrowed native MIDI packet list without retaining pointers beyond the
    callback. *)

open Base
open Ctypes

(* MIDIPacketList is packed. Copy the header before reading unaligned timestamps. *)

(** [iter packets ~f] calls [f ticks bytes] in packet order. The caller must supply a
    valid native list. The four-byte count precedes ten-byte packet headers. Payloads
    are copied. On arm64 the next header starts at a four-byte boundary. *)
let iter packets ~f =
  let bytes = from_voidp char packets in
  let count = Int32.to_int_exn !@(from_voidp int32_t packets) in
  let rec loop p n =
    if n > 0
    then (
      let header = string_from_ptr p ~length:10 in
      let ticks = Stdlib.String.get_int64_ne header 0 in
      let length = Stdlib.String.get_uint16_ne header 8 in
      let payload = string_from_ptr (p +@ 10) ~length in
      f ticks payload;
      let stride = 10 + length in
      let stride =
        if String.equal Architecture.name "arm64"
        then (stride + 3) land lnot 3
        else stride
      in
      loop (p +@ stride) (n - 1))
  in
  loop (bytes +@ 4) count
