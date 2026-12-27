(** Descriptive statistics in the same units as the input samples. *)

(** Median, nearest-rank 95th and 99th percentiles, and largest observation. *)
type t =
  { p50 : float (** Median, interpolated for an even sample count. *)
  ; p95 : float (** Observation at rank ceil(0.95 × n), counting from one. *)
  ; p99 : float (** Observation at rank ceil(0.99 × n), counting from one. *)
  ; maximum : float (** Largest recorded sample, with no outlier trimming. *)
  }
[@@deriving sexp_of, equal]

(** [summarize samples] sorts the observations and averages the two middle values for
    an even-sized median. Returns an error for an empty sample. Supply finite values
    in one unit. *)
val summarize : float list -> t Base.Or_error.t
