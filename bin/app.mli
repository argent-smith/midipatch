open Patch_domain
open Base

val load : string -> Plan.t Or_error.t
val devices : unit -> unit Or_error.t
val routes : Plan.t -> unit Or_error.t

val start
  :  plain:bool
  -> thru:bool
  -> sleep:(float -> unit)
  -> string
  -> Plan.t
  -> unit Or_error.t
