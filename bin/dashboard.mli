open Base

val available : unit -> bool

val start
  :  Core_midi.Client.relay
  -> sleep:(float -> unit)
  -> quit:(unit -> unit)
  -> reload:(unit -> unit)
  -> (report:(Patch_domain.Plan.routes -> unit)
      -> warn:(Error.t -> unit)
      -> unit Or_error.t)
  -> unit Or_error.t
