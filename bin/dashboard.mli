open Base

val available : unit -> bool

val start
  :  Core_midi.Client.relay
  -> quit:(unit -> unit)
  -> reload:(unit -> unit)
  -> (report:(Patch_domain.Plan.routes -> unit)
      -> warn:(Error.t -> unit)
      -> unit Or_error.t Lwt.t)
  -> unit Or_error.t Lwt.t
