open Base

(* 501 различных пакетов, только CC 20–23. *)
let message index =
  Printf.sprintf
    "%c%c%c"
    '\xb0'
    (Char.of_int_exn (20 + (index / 128)))
    (Char.of_int_exn (index % 128))
;;
