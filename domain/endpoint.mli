(** Direction-specific endpoint identities and exact display-name lookup. *)

open Base

(** A native endpoint reference whose direction is part of its type. References are
    meaningful only while the endpoint exists. *)
module type Id = sig
  (** Opaque identifier within one direction. *)
  type t [@@deriving compare, equal, sexp_of]

  (** [of_int n] wraps the native reference [n] without checking availability. *)
  val of_int : int -> t

  (** [to_int id] recovers the native reference for system calls. *)
  val to_int : t -> int
end

(** Ports from which the router receives packets. *)
module Source : Id

(** Ports to which the router sends packets. *)
module Destination : Id

(** A snapshot of display names for a single direction. *)
type 'a index

(** [index ports] retains every occurrence of each name so that ambiguous matches
    remain detectable. *)
val index : (string * 'a) list -> 'a index

(** [find ports name] returns [Ok None] for an absent name and [Ok (Some id)] for a
    unique match. Multiple matches are an error, even if the references are equal.

    For example, [find (index ["Keys", 1]) "Pads"] returns [Ok None]. *)
val find : 'a index -> string -> 'a option Or_error.t
