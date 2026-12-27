(** Interactive terminal session for the callback relay. *)

open Base

(** [available ()] checks that both standard streams are terminals and that [TERM] is
    set, nonempty and different from [dumb]. *)
val available : unit -> bool

(** [start ~runloop relay ~sleep ~quit ~reload run] supplies display callbacks to [run].
    Keyboard and refresh fibers share the router domain. [quit] and [reload] request
    actions from the router. [sleep] takes seconds. The switch stops both fibers and
    releases the terminal on exit or cancellation. *)
val start
  :  runloop:bool
  -> Core_midi.Client.relay
  -> sleep:(float -> unit)
  -> quit:(unit -> unit)
  -> reload:(unit -> unit)
  -> (report:(Patch_domain.Plan.routes -> unit)
      -> warn:(Error.t -> unit)
      -> unit Or_error.t)
  -> unit Or_error.t
