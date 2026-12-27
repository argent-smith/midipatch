(** Scoped CoreMIDI topology notifications. *)

(** [with_watcher mgr f] creates the first MIDI client on a dedicated
    domain. The single consumer given to [f] waits for a batch of changes.
    Refresh the entire snapshot after each wake. Return from [f] to stop
    the native loop and join its domain. *)
val with_watcher : _ Eio.Domain_manager.t -> ((unit -> unit) -> 'a) -> 'a
