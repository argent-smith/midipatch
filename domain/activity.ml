(** Packet-local MIDI parser for bounded dashboard summaries. *)

open Base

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

let empty = { notes = 0; controls = 0; programs = 0; clocks = 0; other = 0; recent = [] }

(* The display consumes frames newest first. Bound memory even if a slow terminal
   falls behind a burst of program changes. *)
let record t event = { t with recent = event :: List.take t.recent 15 }

(* Status is the most recent channel status byte. Pending means that one data byte of
   a two-byte message has arrived. Real-time messages preserve both values, while
   system common and SysEx boundaries clear them. *)
let add initial data =
  let rec loop i status pending t =
    if i = String.length data
    then t
    else (
      let b = Char.to_int data.[i] in
      let next = loop (i + 1) in
      let realtime = next status pending in
      match b with
      | 0xf8 -> realtime { t with clocks = t.clocks + 1 }
      | 0xfa -> realtime (record t Start)
      | 0xfb -> realtime (record t Continue)
      | 0xfc -> realtime (record t Stop)
      | b when b >= 0xf8 -> realtime { t with other = t.other + 1 }
      | b when b >= 0xf0 -> next 0 false { t with other = t.other + 1 }
      | b when b >= 0x80 -> next b false t
      | _ ->
        let finish = next status false in
        (match status land 0xf0 with
         | 0 -> finish t
         | 0xc0 ->
           finish
             (record
                { t with programs = t.programs + 1 }
                (Program (1 + (status land 15), b)))
         | 0xd0 -> finish { t with other = t.other + 1 }
         | _ when not pending -> next status true t
         | 0x80 | 0x90 -> finish { t with notes = t.notes + 1 }
         | 0xb0 -> finish { t with controls = t.controls + 1 }
         | _ -> finish { t with other = t.other + 1 }))
  in
  loop 0 0 false initial
