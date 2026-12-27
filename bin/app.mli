(** Application boundary between configuration, CoreMIDI and the routing loop. *)

open Patch_domain
open Base

(** [load file] reads and validates a JSON plan without opening a MIDI client. File
    and decoding errors are returned together with their diagnostic text. *)
val load : string -> Plan.t Or_error.t

(** [devices ()] prints the current source and destination names to standard output. *)
val devices : unit -> unit Or_error.t

(** [routes plan] reports availability in plan order without opening connections. An
    offline endpoint is a reportable state. *)
val routes : Plan.t -> unit Or_error.t

(** [start ~ui_mgr ~watch ~plain ~thru ~sleep file initial] runs [initial] until a stop request.
    [ui_mgr] isolates the terminal when present. [watch] supplies the optional dedicated topology waiter. Reloads read [file]. [thru] selects legacy system connections and disables the
    dashboard. Otherwise [plain] disables monitoring and uses text logs. [sleep]
    suspends the calling fiber for a duration in seconds. *)
val start
  :  ui_mgr:_ Eio.Domain_manager.t option
  -> watch:(unit -> unit) option
  -> plain:bool
  -> thru:bool
  -> sleep:(float -> unit)
  -> string
  -> Plan.t
  -> unit Or_error.t
