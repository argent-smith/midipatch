(** Shared terminal palette and cell-aware text primitives. *)
open Base

open Dashboard_model
module I = Notty.I

(** Build a true-color foreground attribute from eight-bit components. *)
let color r g b = Notty.A.fg (Notty.A.rgb_888 ~r ~g ~b)

(** Highlight commands, controller traffic and timing pulses. *)
let accent = color 112 232 244

(** Secondary labels, inactive meters and timestamps. *)
let quiet = color 135 144 186

(** Available routes and note activity. *)
let live = color 123 239 186

(** Warnings, missing endpoints and program changes. *)
let amber = color 255 206 118

(** Map each console category to the same palette used for the corresponding route
    state. *)
let style = function
  | Info -> quiet
  | Connected -> live
  | Warning -> amber
  | Midi_event -> accent

(** Replace ASCII control characters in device names and diagnostics before
    rendering. *)
let clean s =
  String.map s ~f:(fun c -> if Char.to_int c < 32 || Char.to_int c = 127 then ' ' else c)

(** Substitute a warning marker when the terminal backend rejects a string. *)
let text style s =
  try I.string style (clean s) with
  | Invalid_argument _ -> I.string amber "?"

(** Keep both ends of a long label. The suffix often distinguishes multiple ports on
    the same device. *)
let clip style n s =
  let image = text style s in
  let len = I.width image in
  if len <= n
  then image
  else (
    let left = (n - 1) / 2 in
    I.hcat
      [ I.hcrop 0 (len - left) image
      ; text style "…"
      ; I.hcrop (len - (n - 1 - left)) 0 image
      ])

let violet = color 183 167 255
let pink = color 255 145 199
let white = color 224 227 255
let bg r g b = Notty.A.bg (Notty.A.rgb_888 ~r ~g ~b)
let panel = bg 37 38 70
let current = bg 68 54 116
let stripe = bg 37 37 39
let badge = Notty.A.( ++ ) (color 20 18 42) (bg 183 167 255)
let themed ink paper = Notty.A.(ink ++ paper)
let put = Screen.put
let write ctx y x style s = put ctx y x (text style s)

let fill ctx y x width style s =
  let img = clip style width s in
  put ctx y x (I.hcat [ img; I.char style ' ' (width - I.width img) 1 ])

(** Infer roles from configured names so a temporarily missing endpoint
    does not change the visual identity of the other ports. *)
type role =
  | Input
  | Hub
  | Receiver

let role routes name =
  let matches field =
    List.exists routes ~f:(fun ((edge : Patch_domain.Plan.edge), _) ->
      String.equal (field edge) name)
  in
  match matches (fun e -> e.source), matches (fun e -> e.destination) with
  | true, true -> Hub
  | true, false -> Input
  | _ -> Receiver

let equipment t name =
  match role t.routes name with
  | Input -> themed (color 225 237 252) (bg 38 52 74)
  | Hub -> themed (color 24 21 41) (bg 199 186 255)
  | Receiver -> color 241 243 248

let source_title ctx t id y x width =
  let name = source_name t.routes id in
  fill ctx y x width (equipment t name) (" " ^ name)
