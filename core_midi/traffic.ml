(** Capture events from two input ports without adding a forwarding path. Output
    allocation is a separate, explicit operation. *)

open Base
open Patch_domain
open Ctypes

type t =
  { session : Session.t
  ; edge : Plan.edge
  ; time : unit -> float
  ; capture : unit -> (Stress.sample list * Stress.sample list) Or_error.t
  }

let now t = t.time ()
let read t = t.capture ()

let find ports name =
  let open Or_error.Monad_infix in
  Endpoint.find (Endpoint.index ports) name
  >>= fun endpoint ->
  Or_error.of_option endpoint ~error:(Error.createf "Нет порта %s" name)

(* Convert native packet ticks and local clock reads with the same scale. Subtract
   the origin in integer ticks before converting to floating point. *)
let timebase () =
  let info = Foreign.foreign "mach_timebase_info" (ptr uint32_t @-> returning int) in
  let absolute = Foreign.foreign "mach_absolute_time" (void @-> returning uint64_t) in
  let pair = allocate_n uint32_t ~count:2 in
  if info pair <> 0 then failwith "mach_timebase_info";
  let component p = Float.of_int (Unsigned.UInt32.to_int !@p) in
  let scale = component pair /. component (pair +@ 1) /. 1e6 in
  let origin = Unsigned.UInt64.to_int64 (absolute ()) in
  let ms ticks = Int64.to_float Int64.(ticks - origin) *. scale in
  ms, fun () -> ms (Unsigned.UInt64.to_int64 (absolute ()))

(* MIDIPacketList is packed. Copy the header before reading unaligned timestamps. *)

(* Keep each stream in reverse order for inexpensive appends. Preserve order within a
   packet on reversal. Store errors for the reader instead of raising across the
   callback boundary. *)
let receive ms samples failure packets _ _ =
  try
    Packet.iter packets ~f:(fun ticks payload ->
      let events = Stress.decode ~at:(ms ticks) payload in
      if not (List.is_empty events)
      then (
        if Int64.equal ticks 0L then failwith "CoreMIDI: отсутствует метка времени";
        let size, rev = Atomic.get samples in
        let size = size + List.length events in
        if size > 500000 then failwith "Переполнение буфера MIDI";
        Atomic.set samples (size, List.rev_append events rev)))
  with
  | exn -> Atomic.set failure (Some (Error.of_exn exn))

(* Both observations are sources from the perspective of the monitor. Resolve the hub
   as a destination only if transmission is requested. *)
let with_monitor (edge : Plan.edge) f =
  Session.with_session (fun ({ api = (module B); client; retain; _ } as session) ->
    let open Or_error.Monad_infix in
    let sources = B.sources () in
    Or_error.map2
      (find sources edge.source)
      (find sources edge.destination)
      ~f:(fun a b -> a, b)
    >>= fun (source, hub) ->
    let ms, time = timebase () in
    let failure = Atomic.make None in
    let listen name id =
      let samples = Atomic.make (0, []) in
      let callback = retain (receive ms samples failure) in
      let input = B.endpoint client name (fun c n -> B.make_in c n callback null) in
      B.check "MIDIPortConnectSource" (B.attach input id null);
      fun () -> List.rev (snd (Atomic.get samples))
    in
    let input = listen "Clock input" source in
    let output = listen "Clock return" hub in
    let capture () =
      Option.map (Atomic.get failure) ~f:Result.fail
      |> Option.value_or_thunk ~default:(fun () -> Ok (input (), output ()))
    in
    f { session; edge; time; capture })

(* Prepare all 128 payloads once per output port. A zero packet timestamp requests
   immediate delivery. Keep the buffers alive in the returned closure. *)
let sender { session = { api = (module B); client; _ }; edge; _ } =
  let open Or_error.Monad_infix in
  find (B.destinations ()) edge.destination
  >>= fun dst ->
  Or_error.try_with (fun () ->
    let port = B.endpoint client "CC 119 stress" B.make_out in
    let packets =
      Array.init 128 ~f:(fun i ->
        let packet = to_voidp (allocate_n char ~count:512) in
        let pos = B.start_packet packet in
        if
          is_null
            (B.add_packet
               packet
               (Unsigned.Size_t.of_int 512)
               pos
               Unsigned.UInt64.zero
               (Unsigned.Size_t.of_int 3)
               (Stress.message i))
        then failwith "MIDIPacketListAdd";
        packet)
    in
    fun i -> B.check "MIDISend" (B.send port dst packets.(i % 128)))
