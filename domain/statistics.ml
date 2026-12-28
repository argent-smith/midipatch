(** Summarize a completed measurement window outside the MIDI callback. *)

open Base

type t =
  { p50 : float
  ; p95 : float
  ; p99 : float
  ; maximum : float
  }
[@@deriving sexp_of, equal]

(* Sort once for all ranks. For positive sample counts, integer division of (p * n -
   1) by 100 gives the zero-based nearest-rank index, including when p * n is an
   exact multiple of 100. *)
let summarize samples =
  let values = List.sort samples ~compare:Float.compare |> List.to_array in
  let n = Array.length values in
  if n = 0
  then Or_error.error_string Locale.(get empty_sample)
  else (
    let p50 = (values.((n - 1) / 2) +. values.(n / 2)) /. 2. in
    Ok
      { p50
      ; p95 = values.(((95 * n) - 1) / 100)
      ; p99 = values.(((99 * n) - 1) / 100)
      ; maximum = values.(n - 1)
      })
