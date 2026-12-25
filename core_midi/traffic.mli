open Base
open Patch_domain

type t

val with_monitor : Plan.edge -> (t -> unit Or_error.t Lwt.t) -> unit Or_error.t Lwt.t
val now : t -> float
val read : t -> (Stress.sample list * Stress.sample list) Or_error.t
val sender : t -> (int -> unit) Or_error.t
