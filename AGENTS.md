# midipatch contributor guidelines

Use the local `_opam` switch in the project root. Activate it in fish with
`eval (opam env --switch=. --set-switch --shell=fish)`.

- Write project code in OCaml. Use ctypes and Foreign for CoreMIDI without
  custom C stubs. Keep system bindings in `core_midi/` and keep `domain/`
  free of I/O, Eio and CoreMIDI dependencies. Call `Eio_main.run` only at
  the CLI boundary. Use `Or_error` for expected failures.
- Use Cmdliner for the CLI, Eio for fibers and domains, and Base or
  Core for data structures and errors. Use the standard library at system
  and third-party API boundaries.
- Prefer infix monadic operators for dependent steps and applicative
  combinators for independent checks. Use pattern matching for domain
  variants and cases that require distinct control flow.
- Keep queries and commands separate. Read port state through `snapshot`,
  compute the delta without side effects, then issue connection commands.
  A failed query must leave active routes intact.
- Review new code before delivery. Check responsibilities, nesting,
  error paths and resource cleanup. Prefer short functions with names
  that explain intent. Keep related steps together when extraction
  would add indirection. Use combinators when they clarify data flow.
- Open Infix locally to avoid conflicts.
  Use ppx_jane and ppx_yojson_conv for codecs, comparisons and conversions.
  Review public interfaces in `.mli` files.
- Write tests with Alcotest. Separate pure planning and connection management
  from hardware. Substitute system operations in regular tests.
- Keep routes temporary. Verify cleanup on shutdown and exceptions.
- Work in fish. Run `dune build`, `dune runtest` and markdownlint.
  Write documentation and commit messages in English. Keep English and
  Russian application text together in `domain/messages.tsv`.
- When changing dependencies, check APIs against Context7, DeepWiki and
  installed interfaces. Verify system types against the macOS SDK headers.
- Keep hardware output tests separate from virtual measurements. Check
  active routes in other applications to prevent duplicates and feedback.
