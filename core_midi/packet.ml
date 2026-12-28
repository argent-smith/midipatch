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

(** Convert native packet ticks and local clock reads with the same scale. Subtract
   the origin in integer ticks before converting to floating point. *)
let timebase () =
  let info = Foreign.foreign "mach_timebase_info" (ptr uint32_t @-> returning int) in
  let absolute = Foreign.foreign "mach_absolute_time" (void @-> returning uint64_t) in
  let pair = allocate_n uint32_t ~count:2 in
  if info pair <> 0 then failwith "mach_timebase_info";
  let component p = Float.of_int (Unsigned.UInt32.to_int !@p) in
  let scale = component pair /. component (pair +@ 1) /. 1e6 in
  let origin = Unsigned.UInt64.to_int64 (absolute ()) in
  let ms ticks = Int64.to_float Int64.(ticks - origin) *. scale in
  ms, fun () -> ms (Unsigned.UInt64.to_int64 (absolute ()))
