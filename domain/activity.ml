(** Packet-local MIDI parser for bounded dashboard summaries. *)

open Base

type event =
  | Program of int * int
  | Start
  | Continue
  | Stop
[@@deriving equal]

(** Message data for the tracker. A zero velocity denotes a release. *)
type detail =
  | Pulse
  | Transport of event
  | Note of int * int * int
  | Control of int * int * int
[@@deriving equal]

(** Host milliseconds and payload. The order of ties within a packet is stable. *)
type sample =
  { at : float
  ; detail : detail
  }
[@@deriving equal]

type t =
  { notes : int
  ; controls : int
  ; programs : int
  ; clocks : int
  ; other : int
  ; trace : sample list (** Up to 256 samples per drain, newest first. *)
  ; seen : int (** Total tracker events, including overflow. *)
  ; recent : event list
  }
[@@deriving equal]

let empty =
  { notes = 0
  ; controls = 0
  ; programs = 0
  ; clocks = 0
  ; other = 0
  ; trace = []
  ; seen = 0
  ; recent = []
  }

(* The display consumes frames newest first. Bound memory even if a slow terminal
   falls behind a burst of program changes. *)
let capture at t detail =
  let trace = if t.seen >= 256 then t.trace else { at; detail } :: t.trace in
  { t with trace; seen = t.seen + 1 }

let record at t event =
  capture at { t with recent = event :: List.take t.recent 15 } (Transport event)

(* Status is the most recent channel status byte. Pending holds the first data byte
   of a two-byte message, or -1. Real-time messages preserve both values, while
   system common and SysEx boundaries clear them. *)
let add ?(at = 0.) initial data =
  let record = record at in
  let rec loop i status pending t =
    if i = String.length data
    then t
    else (
      let b = Char.to_int data.[i] in
      let next = loop (i + 1) in
      let realtime = next status pending in
      match b with
      | 0xf8 -> realtime (capture at { t with clocks = t.clocks + 1 } Pulse)
      | 0xfa -> realtime (record t Start)
      | 0xfb -> realtime (record t Continue)
      | 0xfc -> realtime (record t Stop)
      | b when b >= 0xf8 -> realtime { t with other = t.other + 1 }
      | b when b >= 0xf0 -> next 0 (-1) { t with other = t.other + 1 }
      | b when b >= 0x80 -> next b (-1) t
      | _ ->
        let finish = next status (-1) in
        (match status land 0xf0 with
         | 0 -> finish t
         | 0xc0 ->
           finish
             (record
                { t with programs = t.programs + 1 }
                (Program (1 + (status land 15), b)))
         | 0xd0 -> finish { t with other = t.other + 1 }
         | _ when pending < 0 -> next status b t
         | 0x80 | 0x90 ->
           let velocity = if status land 0xf0 = 0x80 then 0 else b in
           finish
             (capture
                at
                { t with notes = t.notes + 1 }
                (Note (1 + (status land 15), pending, velocity)))
         | 0xb0 ->
           finish
             (capture
                at
                { t with controls = t.controls + 1 }
                (Control (1 + (status land 15), pending, b)))
         | _ -> finish { t with other = t.other + 1 }))
  in
  loop 0 0 (-1) initial
