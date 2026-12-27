(** Pure decoding and analysis of a controller stream and its hub return. All
    timestamps and delays are in milliseconds on a common time base. *)

open Base

(** [Program channel] retains only the one-based channel. [Control value] represents
    CC 119 on channel 16. [Clock] denotes a MIDI timing pulse. *)
type event =
  | Clock (** A single timing pulse (0xF8). *)
  | Program of int (** One-based channel of a scene request or reply. *)
  | Control of int (** Seven-bit sequence value on channel 16, controller 119. *)

(** A decoded event with the timestamp of its containing packet. *)
type sample =
  { at : float (** Milliseconds relative to the monitor origin. *)
  ; event : event (** The decoded message at this packet timestamp. *)
  }

(** [pulses] counts matched input clocks. [bpm] assumes 24 pulses per quarter note.
    [latency] summarizes return minus input time. [jitter] summarizes absolute
    changes in consecutive delays. *)
type report =
  { pulses : int (** Number of matched Clock pairs in the selected window. *)
  ; bpm : float (** Tempo inferred from the mean input interval. *)
  ; latency : Statistics.t (** Return time minus input time in milliseconds. *)
  ; jitter : Statistics.t (** Absolute successive latency differences in milliseconds. *)
  }

(** [message i] builds the three bytes of CC 119 on channel 16 with value [i mod
    128]. Use a nonnegative sequence number starting at zero. *)
val message : int -> string

(** [decode ~at bytes] extracts relevant events in wire order from one packet.
    Real-time bytes can interrupt running status. All extracted events share [at]. *)
val decode : at:float -> string -> sample list

(** Check baseline (1–60 seconds), measurement duration (1–300 seconds) and target
    rate (1–1000 messages per second), collecting all violations. *)
val validate : baseline:int -> duration:int -> rate:int -> unit Or_error.t

(** [route plan] selects the only edge whose source never occurs as a destination.
    Zero or multiple such edges make the measurement path ambiguous. *)
val route : Plan.t -> Plan.edge Or_error.t

(** [clocks samples] extracts pulse times in input order without sorting. *)
val clocks : sample list -> float list

(** [programs ~channel samples] extracts program-change times for a one-based
    channel, preserving input order. *)
val programs : channel:int -> sample list -> float list

(** [responses requests replies] pairs timestamps by position. Empty series, unequal
    counts or replies preceding requests are errors. Matching does not verify program
    numbers. *)
val responses : float list -> float list -> Statistics.t Or_error.t

(** [check_controls ~sent samples] checks the count and repeating 0–127 sequence of
    captured test controls. Other events are ignored. *)
val check_controls : sent:int -> sample list -> unit Or_error.t

(** [analyze ~start ~stop input output] selects input pulses from [start] inclusive
    to [stop] exclusive. Returns are selected within half a mean period of the outer
    pulses. Matching requires at least two inputs, equal counts, strictly increasing
    timestamps on each side and delays from zero up to but excluding half a period.
    Ambiguous windows fail as a whole. *)
val analyze : start:float -> stop:float -> float list -> float list -> report Or_error.t

(** Positional statistics for equal, strictly ordered streams. [pairs] holds
    input and return times. Treat all pairs as provisional when [ambiguous]
    is nonzero. [validation] preserves the first strict failure. *)
type observation =
  { stats : report
  ; validation : unit Or_error.t
  ; pairs : (float * float) list
  ; ambiguous : int
  }

(** [observe] retains suspect distributions without relaxing [analyze]. *)
val observe
  :  start:float
  -> stop:float
  -> float list
  -> float list
  -> observation Or_error.t
