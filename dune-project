(lang dune 3.18)
(name midipatch)
(source (github argent-smith/midipatch))
(authors "Pavel Argentov")
(license BSD-3-Clause)
(maintainers "Pavel Argentov <448040+argent-smith@users.noreply.github.com>")
(generate_opam_files true)
(package
 (name midipatch)
 (synopsis "CoreMIDI router for macOS")
 (depends (ocaml (>= 5.4)) base stdio (cmdliner (>= 1.3.0)) (eio (>= 1.7)) eio_main notty-community ctypes ctypes-foreign yojson
  (ocsigen-i18n (and :build (>= 6.0.0))) ppx_jane ppx_yojson_conv ppx_yojson_conv_lib (alcotest :with-test)
  (ocaml-lsp-server :with-dev-setup)
  (ocamlformat (and :with-dev-setup (= 0.30.0)))))
