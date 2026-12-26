open Patch_domain
open Base

val load : string -> Plan.t Or_error.t
val devices : unit -> unit Or_error.t Lwt.t
val routes : Plan.t -> unit Or_error.t Lwt.t
val start : plain:bool -> thru:bool -> string -> Plan.t -> unit Or_error.t Lwt.t
