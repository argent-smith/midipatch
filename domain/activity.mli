(** Per-source MIDI activity for one display interval. *)

(** Console events. [Program (channel, number)] uses channels 1–16 and the raw
    program number 0–127. Transport messages have no channel. *)
type event =
  | Program of int * int
  (** One-based MIDI channel and unmodified seven-bit program number. *)
  | Start (** Start playback from the beginning. *)
  | Continue (** Resume playback at the current position. *)
  | Stop (** Stop playback without clearing the position. *)
[@@deriving equal]

(** Message counts and at most 16 console events, newest first. Both note-on and
    note-off increment [notes]. Transport events appear only in [recent]. *)
type t =
  { notes : int (** Completed note-on and note-off messages, including zero velocity. *)
  ; controls : int (** Control changes on all channels. *)
  ; programs : int
    (** All program changes, even those evicted from the console history. *)
  ; clocks : int (** Timing pulses, counted separately from transport. *)
  ; other : int (** Remaining counted messages and system status bytes. *)
  ; recent : event list
    (** Up to 16 transport and program events in reverse arrival order. *)
  }
[@@deriving equal]

(** Zero counters and no retained events. *)
val empty : t

(** [add frame bytes] folds one packet into [frame]. Running status survives
    interleaved real-time bytes within the packet. Incomplete messages and running
    status do not carry over to another call. *)
val add : t -> string -> t
