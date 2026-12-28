(** Interpret capture buffers after recording so that sorting and pairing stay off
    the MIDI receive path. *)

open Base

type event =
  | Clock
  | Program of int
  | Control of int

type sample =
  { at : float
  ; event : event
  }

type report =
  { pulses : int
  ; bpm : float
  ; latency : Statistics.t
  ; jitter : Statistics.t
  }

let validate ~baseline ~duration ~rate =
  let bound name n limit =
    if n >= 1 && n <= limit then Ok () else Or_error.errorf "%s: 1–%d" name limit
  in
  Or_error.combine_errors_unit
    [ bound "baseline" baseline 60
    ; bound "duration" duration 300
    ; bound "rate" rate 1000
    ]

(* Count root edges rather than distinct root names. A single controller with two
   outgoing routes still leaves the intended hub ambiguous. *)
let route plan =
  let edges = Plan.edges plan in
  let targets =
    Set.of_list (module String) (List.map edges ~f:(fun e -> e.destination))
  in
  match List.filter edges ~f:(fun e -> not (Set.mem targets e.source)) with
  | [ edge ] -> Ok edge
  | _ -> Or_error.error_string Locale.(get stress_route)

(* The status byte selects control change on channel 16. The repeated seven-bit value
   doubles as an order check. *)
let message i = Printf.sprintf "\191\119%c" (Char.of_int_exn (i % 128))

(* CoreMIDI packets can contain multiple messages with interleaved realtime bytes. *)
let decode ~at data =
  let push acc event = { at; event } :: acc in
  let rec loop i status first acc =
    if i = String.length data
    then List.rev acc
    else (
      let byte = Char.to_int data.[i] in
      let next = loop (i + 1) in
      if byte >= 0xf8
      then next status first (if byte = 0xf8 then push acc Clock else acc)
      else if byte >= 0x80
      then next byte None acc
      else if status land 0xf0 = 0xc0
      then next status None (push acc (Program (1 + (status land 15))))
      else if status = 0xbf
      then (
        match first with
        | None -> next status (Some byte) acc
        | Some cc -> next status None (if cc = 119 then push acc (Control byte) else acc))
      else next status None acc)
  in
  loop 0 0 None []

let clocks samples =
  List.filter_map samples ~f:(function
    | { at; event = Clock } -> Some at
    | _ -> None)

let programs ~channel samples =
  List.filter_map samples ~f:(function
    | { at; event = Program ch } when ch = channel -> Some at
    | _ -> None)

(* The capture keeps the PC channel but discards the program number. One response per
   request, in order, is a prerequisite for interpreting this distribution. *)
let responses requests replies =
  if List.length requests <> List.length replies
  then
    Or_error.error_string
      (Locale.(render pc_mismatch)
         ~requests:(List.length requests)
         ~replies:(List.length replies)
         ())
  else (
    let delays = List.map2_exn replies requests ~f:( -. ) in
    if List.exists delays ~f:(fun d -> Float.(d < 0.))
    then Or_error.error_string Locale.(get early_pc)
    else Statistics.summarize delays)

(* Verify length independently of the modulo counter. A missing complete cycle would
   otherwise be invisible in the remaining values. *)
let check_controls ~sent samples =
  let values =
    List.filter_map samples ~f:(function
      | { event = Control v; _ } -> Some v
      | _ -> None)
  in
  let received = List.length values in
  if received <> sent
  then Or_error.error_string (Locale.(render cc_mismatch) ~sent ~received ())
  else if List.existsi values ~f:(fun i v -> v <> i % 128)
  then Or_error.error_string Locale.(get cc_order)
  else Ok ()

(* Preserve capture order. Sorting could hide a reversal or an ambiguous pair of
   identical timestamps. *)
let check_order label times =
  let rec loop index = function
    | a :: (b :: _ as rest) ->
      if Float.(b > a)
      then loop (index + 1) rest
      else
        Or_error.error_string
          (Locale.(render clock_order) ~label ~index ~delta:(b -. a) ())
    | _ -> Ok ()
  in
  loop 2 times

let check_delays ~half delays =
  match List.findi delays ~f:(fun _ d -> Float.(d < 0. || d >= half)) with
  | None -> Ok ()
  | Some (i, d) ->
    Or_error.error_string
      (Locale.(render clock_range) ~index:(i + 1) ~delay:d ~limit:half ())

(* Use the first and last input pulse to estimate the period without assuming a fixed
   tempo. The return window extends by half a period on either side to include
   delayed boundary pulses. *)
type observation =
  { stats : report
  ; validation : unit Or_error.t
  ; pairs : (float * float) list
  ; ambiguous : int
  }

let observe ~start ~stop input output =
  let src = List.filter input ~f:(fun t -> Float.(t >= start && t < stop)) in
  let pulses = List.length src in
  if pulses < 2
  then Or_error.error_string Locale.(get few_pulses)
  else (
    let first = List.hd_exn src
    and last = List.last_exn src in
    let period = (last -. first) /. Float.of_int (pulses - 1) in
    let half = period /. 2. in
    let dst =
      List.filter output ~f:(fun t -> Float.(t >= first -. half && t < last +. half))
    in
    if pulses <> List.length dst
    then
      Or_error.error_string
        (Locale.(render clock_mismatch) ~input:pulses ~output:(List.length dst) ())
    else (
      let delays = List.map2_exn dst src ~f:( -. ) in
      let open Or_error.Monad_infix in
      check_order Locale.(get clock_input) src
      >>= fun () ->
      check_order Locale.(get clock_return) dst
      >>= fun () ->
      let outside d = Float.(d < 0. || d >= half) in
      (* Subtracting successive delays cancels timing variation already present at
         the controller. Take the magnitude before computing percentiles. *)
      let changes =
        List.map2_exn (List.tl_exn delays) (List.drop_last_exn delays) ~f:(fun a b ->
          Float.abs (a -. b))
      in
      Or_error.map2
        (Statistics.summarize delays)
        (Statistics.summarize changes)
        ~f:(fun latency jitter ->
          { stats = { pulses; bpm = 2500. /. period; latency; jitter }
          ; validation = check_delays ~half delays
          ; pairs = List.zip_exn src dst
          ; ambiguous = List.count delays ~f:outside
          })))

let analyze ~start ~stop input output =
  let open Or_error.Monad_infix in
  observe ~start ~stop input output
  >>= fun window -> window.validation >>| fun () -> window.stats
