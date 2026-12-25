type t =
  { p50 : float
  ; p95 : float
  ; p99 : float
  ; maximum : float
  }
[@@deriving sexp_of, equal]

val summarize : float list -> t Base.Or_error.t
