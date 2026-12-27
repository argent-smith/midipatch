(** Scoped CoreMIDI access. Use one client for each lifetime and keep all derived
    handles within its callback. *)

open Base
open Patch_domain

(** Owner of the native client, ports and retained callbacks. *)
type t

(** A temporary system Thru handle, distinct from a callback route. *)
type connection

(** Display names paired with direction-specific references. Names need not be
    unique. *)
type ports =
  { sources : (string * Endpoint.Source.t) list
    (** Input names and references, including duplicate display names. *)
  ; destinations : (string * Endpoint.Destination.t) list
    (** Output names and references from the same enumeration pass. *)
  }

(** [with_client f] creates an unwatched client, runs [f] and disposes the client
    even if [f] raises. Normal return combines operation and disposal errors. *)
val with_client : (t -> 'a Or_error.t) -> 'a Or_error.t

(** [with_watcher f] also subscribes to topology and property notifications. Service
    the run loop on the creating thread with {!changed}. *)
val with_watcher : (t -> 'a Or_error.t) -> 'a Or_error.t

(** [changed client] pumps pending notifications and consumes the coalesced change
    flag. Multiple changes may produce a single [true]. *)
val changed : t -> bool

(** [ports client] enumerates both directions. A native lookup failure triggers one
    complete retry to handle disappearing endpoints. An incomplete snapshot is never
    returned. *)
val ports : t -> ports Or_error.t

(** [connect client route] creates one legacy system Thru connection. Release it
    explicitly with {!disconnect}. *)
val connect : t -> Route.t -> connection Or_error.t

(** [disconnect client handle] asks CoreMIDI to dispose of the Thru connection. A
    native error is returned to the owner. *)
val disconnect : t -> connection -> unit Or_error.t

(** Shared input and output ports with one subscription per active source. Serialize
    route changes on the router domain. *)
type relay

(** [relay client ~monitor] creates the callback backend. Enabling [monitor] collects
    per-source activity after forwarding. *)
val relay : t -> monitor:bool -> relay Or_error.t

(** [forward relay route] adds a new pair and returns the route as its removal
    handle. Add a given pair only once. *)
val forward : relay -> Route.t -> Route.t Or_error.t

(** [remove relay route] forgets an active pair and detaches the source when its last
    destination disappears. *)
val remove : relay -> Route.t -> unit Or_error.t

(** [drain relay] consumes the latest pending callback error, if any. Otherwise it
    exchanges each monitored source frame for an empty one. Unmonitored relays return
    an empty list on success. *)
val drain : relay -> (int * Activity.t) list Or_error.t
