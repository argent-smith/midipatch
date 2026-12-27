(** Timestamped capture of live MIDI traffic and optional generation of a real
    control-change stream. *)

open Base
open Patch_domain

(** A capture session with separate input and return buffers sharing a monotonic time
    origin. *)
type t

(** [with_monitor edge f] listens to the source named by each end of [edge]. The
    destination name must also identify a readable return port. This does not install
    a route. The monitor and its send function expire when [f] exits. *)
val with_monitor : Plan.edge -> (t -> unit Or_error.t) -> unit Or_error.t

(** [now monitor] returns milliseconds relative to the capture origin. Use this clock
    for measurement boundaries. *)
val now : t -> float

(** [read monitor] snapshots controller and return samples in arrival order without
    clearing either buffer. The snapshots are taken independently. A missing
    timestamp on a relevant packet or more than 500000 events per stream invalidates
    capture. *)
val read : t -> (Stress.sample list * Stress.sample list) Or_error.t

(** [sender monitor] opens an output to the hub. Calling the returned function with a
    nonnegative index immediately sends CC 119 on channel 16 with the index modulo
    128. Check all downstream receivers before sending. Setup errors are returned.
    The function raises [Failure] if the native send fails. *)
val sender : t -> (int -> unit) Or_error.t
