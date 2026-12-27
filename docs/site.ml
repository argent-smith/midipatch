(** Assemble a browsable copy of Dune's private odoc pages. Run from the
    repository root after building the HTML tree. No project code is loaded. *)

(** Root of the standalone reference, separate from read-only Dune artifacts. *)
let site = "_build/reference"

(** Join two local path components. *)
let ( / ) = Filename.concat

(** Replace one generated page and close it even on failure. *)
let write path text = Out_channel.with_open_bin path (fun ch -> output_string ch text)

(** Read the original UTF-8 bytes for the source viewer. *)
let read path = In_channel.with_open_bin path In_channel.input_all

(** Map source directories to the corresponding wrapped library roots. *)
let sections =
  [ "domain", "Patch_domain", "Plan validation, endpoint identity and MIDI analysis"
  ; "lib", "Midipatch", "Reconciliation, recovery and connection ownership"
  ; "core_midi", "Core_midi", "Native bindings, packet delivery and capture"
  ; "bin", "Midipatch_cli", "Commands, Eio session and terminal dashboard"
  ; "docs", "Midipatch_docs", "Offline reference generator"
  ; "test", "Midipatch_tests", "Fixtures and regression checks"
  ]

(** Render source text verbatim, including comments hidden by an interface. *)
let escape s =
  let b = Buffer.create (String.length s) in
  String.iter
    (function
      | '<' -> Buffer.add_string b "&lt;"
      | '>' -> Buffer.add_string b "&gt;"
      | '&' -> Buffer.add_string b "&amp;"
      | c -> Buffer.add_char b c)
    s;
  Buffer.contents b

(** Build a complete page with a stylesheet relative to the site root. *)
let page title body =
  Printf.sprintf
    {|<!doctype html><html lang="en"><meta charset="utf-8">
<title>%s</title><link rel="stylesheet" href="odoc.support/odoc.css">
<main class="content"><h1>%s</h1>%s</main></html>|}
    title
    title
    body

(** Format a link from trusted project filenames and labels. *)
let link href title = Printf.sprintf {|<a href="%s">%s</a>|} href title

(** Resolve the current private library suffix in the original build tree. *)
let library_path name =
  let root = "_build/default/_doc/_html" in
  let prefix = String.lowercase_ascii name ^ "@" in
  match Array.to_list (Sys.readdir root) |> List.filter (String.starts_with ~prefix) with
  | [ dir ] -> dir
  | _ -> failwith ("Missing or ambiguous documentation for " ^ name)

(** Give each file a distinct HTML page with links back to its API and the index. *)
let source_page api path =
  let file =
    String.map
      (function
        | '/' -> '-'
        | c -> c)
      path
    ^ ".html"
  in
  let nav = link "index.html" "Contents" ^ " · " ^ link api "Module reference" in
  write
    (site / file)
    (page path (nav ^ "<pre><code>" ^ escape (read path) ^ "</code></pre>"));
  link file (Filename.basename path)

(** Fail generation if a source module has no corresponding API page. *)
let entry dir root file =
  let stem = Filename.remove_extension file in
  let name = String.capitalize_ascii stem in
  let api = root / name / "index.html" in
  if not (Sys.file_exists (site / api)) then failwith ("Missing page " ^ api);
  let sources =
    [ dir / (stem ^ ".mli"); dir / file ]
    |> List.filter Sys.file_exists
    |> List.map (source_page api)
    |> String.concat " · "
  in
  Printf.sprintf "<li>%s · %s</li>" (link api name) sources

(** Supply the parent page expected by odoc's private-library breadcrumbs. *)
let section (dir, name, summary) =
  let package = library_path name in
  let root = package / name in
  let home = root / "index.html" in
  let body =
    Sys.readdir dir
    |> Array.to_list
    |> List.sort String.compare
    |> List.filter (fun file -> Filename.check_suffix file ".ml")
    |> List.map (entry dir root)
    |> String.concat "\n"
  in
  let generated =
    if dir = "core_midi"
    then
      "<li>"
      ^ link (root / "Architecture/index.html") "Architecture"
      ^ " (generated)</li>"
    else ""
  in
  write
    (site / package / "index.html")
    ("<!doctype html><meta charset=\"utf-8\">"
     ^ link "../index.html" "Contents"
     ^ " · "
     ^ link (name / "index.html") name);
  Printf.sprintf
    "<h2>%s</h2><p>%s</p><ul>%s%s</ul>"
    (link home name)
    summary
    body
    generated

let () =
  let guide =
    link "midipatch/architecture.html" "Routing, concurrency and library choices"
  in
  let body = String.concat "\n" (guide :: List.map section sections) in
  write (site / "index.tmp") (page "midipatch" body);
  Sys.rename (site / "index.tmp") (site / "index.html")
