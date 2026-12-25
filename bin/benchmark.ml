open Base
open Patch_domain
open Core_midi.Measurement
open Lwt_result.Infix

let measure backend =
  with_probe backend (fun sample ->
    let rec collect index acc =
      if index > 500
      then Lwt.return (Statistics.summarize acc)
      else sample index >>= fun delay -> collect (index + 1) (delay :: acc)
    in
    Lwt.bind (Lwt_unix.sleep 0.1) (fun () -> sample 0 >>= fun _ -> collect 1 []))
  >|= fun stats ->
  let name =
    match backend with
    | System_thru -> "CoreMIDI Thru"
    | Ocaml_callback -> "OCaml"
  in
  Stdio.printf
    "%s, мкс (500 CC): p50 %.2f, p95 %.2f, max %.2f\n%!"
    name
    stats.p50
    stats.p95
    stats.maximum
;;

let run () =
  List.fold all_of_backend ~init:(Lwt_result.return ()) ~f:(fun acc backend ->
    acc >>= fun () -> measure backend)
;;
