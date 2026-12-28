(** Run the virtual probe series sequentially so only one payload is outstanding at
    any time. *)

open Base
open Patch_domain
open Core_midi.Measurement

(* Allow endpoint setup to settle. Discard probe zero to exclude initial connection
   overhead from the 500 measured round trips. *)
let measure ~sleep backend =
  let open Or_error.Monad_infix in
  with_probe ~sleep backend (fun sample ->
    let rec collect index acc =
      if index > 500
      then Statistics.summarize acc
      else sample index >>= fun delay -> collect (index + 1) (delay :: acc)
    in
    sleep 0.1;
    sample 0 >>= fun _ -> collect 1 [])
  >>| fun stats ->
  let name =
    match backend with
    | System_thru -> "CoreMIDI Thru"
    | Ocaml_callback -> "OCaml"
  in
  Stdio.printf
    "%s\n%!"
    (Locale.(render benchmark)
       ~backend:name
       ~median:stats.p50
       ~p95:stats.p95
       ~maximum:stats.maximum
       ())

let run ~sleep = List.fold_result all_of_backend ~init:() ~f:(fun () -> measure ~sleep)
