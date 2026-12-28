(** Incremental rendering of a dashboard built from single-row fields.
    The terminal domain owns the frame and stops editing it before output. *)
open Base

module I = Notty.I

type field =
  { x : int
  ; image : Notty.image
  }

type t =
  { width : int
  ; rows : field list array
  }

let create (width, height) = { width; rows = Array.create ~len:height [] }

let put t y x image =
  if y >= 0 && y < Array.length t.rows && x < t.width
  then t.rows.(y) <- { x; image } :: t.rows.(y)

let move buf x y = Notty.Direct.move_cursor buf Notty.Cap.ansi (`To (x, y))

(** Notty emits EL just before the last text segment. A field update
    must never erase the rest of its row. Input labels are sanitized
    before rendering, so ESC can only come from the ANSI encoder. *)
let paint buf y x width image =
  let encoded = Buffer.create 128 in
  Notty.Render.to_buffer encoded Notty.Cap.ansi (0, 0) (width, 1) image;
  let text =
    String.substr_replace_all (Buffer.contents encoded) ~pattern:"\027[K" ~with_:""
  in
  move buf x y;
  Buffer.add_string buf text

let same_geometry a b = a.x = b.x && I.width a.image = I.width b.image

(** Same-size dashboard fields never overlap. When a field moves or
    shrinks, compose the row again and overwrite stale cells with spaces. *)
let row buf width y before fields =
  if List.equal same_geometry before fields
  then
    List.iter2_exn before fields ~f:(fun a b ->
      if not (I.equal a.image b.image)
      then paint buf y b.x (Int.min (width - b.x) (I.width b.image)) b.image)
  else (
    let layers = List.map fields ~f:(fun f -> I.pad ~l:f.x f.image) in
    let background = I.char Notty.A.empty ' ' width 1 in
    paint buf y 0 width (I.zcat (layers @ [ background ])))

(** Resize invalidates all saved coordinates. Group the changes as a
    synchronized update and park the hidden cursor on the command line. *)
let diff previous frame =
  let height = Array.length frame.rows in
  let compatible old = old.width = frame.width && Array.length old.rows = height in
  let old = Option.filter previous ~f:compatible in
  let buf = Buffer.create 256 in
  if Option.is_none old then Buffer.add_string buf "\027[0m\027[2J";
  Array.iteri frame.rows ~f:(fun y fields ->
    let before = Option.value_map old ~default:[] ~f:(fun t -> t.rows.(y)) in
    row buf frame.width y before fields);
  if Buffer.length buf = 0
  then ""
  else (
    move buf 0 (Int.max 0 (height - 1));
    "\027[?2026h" ^ Buffer.contents buf ^ "\027[?2026l")
