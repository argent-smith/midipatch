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
let receive ms samples failure packets _ _ =
  try
    let bytes = from_voidp char packets in
    let count = Int32.to_int_exn !@(from_voidp int32_t packets) in
    let rec loop p n =
      if n > 0
      then (
        let header = string_from_ptr p ~length:10 in
        let ticks = Stdlib.String.get_int64_ne header 0 in
        let length = Stdlib.String.get_uint16_ne header 8 in
        let payload = string_from_ptr (p +@ 10) ~length in
        let events = Stress.decode ~at:(ms ticks) payload in
        if not (List.is_empty events)
        then (
          if Int64.equal ticks 0L then failwith "CoreMIDI: отсутствует метка времени";
          let size, rev = Atomic.get samples in
          let size = size + List.length events in
          if size > 500000 then failwith "Переполнение буфера MIDI";
          Atomic.set samples (size, List.rev_append events rev));
        let stride = 10 + length in
        let stride =
          if String.equal Architecture.name "arm64"
          then (stride + 3) land lnot 3
          else stride
        in
        loop (p +@ stride) (n - 1))
    in
    loop (bytes +@ 4) count
  with
  | exn -> Atomic.set failure (Some (Error.of_exn exn))

let with_monitor (edge : Plan.edge) f =
  Session.with_session (fun ({ api = (module B); client; retain } as session) ->
    let open Lwt_result.Infix in
    let sources = B.sources () in
    Lwt_result.lift
      (Or_error.map2
         (find sources edge.source)
         (find sources edge.destination)
         ~f:(fun a b -> a, b))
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
