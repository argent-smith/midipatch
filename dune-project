(lang dune 3.18)
(name midipatch)
(generate_opam_files true)
(package
 (name midipatch)
 (synopsis "Маршрутизатор CoreMIDI для macOS")
 (depends (ocaml (>= 5.3)) base stdio cmdliner lwt ctypes ctypes-foreign yojson
  ppx_jane ppx_yojson_conv ppx_yojson_conv_lib (alcotest :with-test)))
