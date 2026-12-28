(** Resolve the process locale once. Ocsigen generates the typed message
    functions from [messages.tsv]. Pass the language explicitly so no domain
    needs to mutate the generator's global language setting. *)
open Base

include Messages.Tr

let detect getenv =
  let read key =
    Option.bind (getenv key) ~f:(fun s ->
      let value = String.strip s in
      Option.some_if (not (String.is_empty value)) (String.lowercase value))
  in
  match List.find_map [ "MIDIPATCH_LANG"; "LC_ALL"; "LC_MESSAGES"; "LANG" ] ~f:read with
  | None -> Messages.default_language
  | Some value ->
    let tag = List.hd_exn (String.split_on_chars value ~on:[ '_'; '-'; '.'; '@' ]) in
    (try Messages.language_of_string tag with
     | Messages.Unknown_language _ -> Messages.default_language)

let language = detect Stdlib.Sys.getenv_opt
let render message = message ?lang:(Some language) ()
let get message = render message ()
