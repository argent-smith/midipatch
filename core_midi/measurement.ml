open Base
open Patch_domain
open Ctypes

type backend =
  | System_thru
  | Ocaml_callback
[@@deriving enumerate, sexp_of]

let create ({ api = (module B); client; retain; _ } as session : Session.t) backend =
  let open B in
  let received = Atomic.make None
  and expected = Atomic.make "" in
  let receive packets _ _ =
    let at = timestamp () in
    (* MIDIPacketList uses 4-byte alignment: count, timestamp, length, data. *)
    let bytes = from_voidp char packets in
    if
      Int32.equal !@(from_voidp int32_t packets) 1l
      && Unsigned.UInt16.to_int !@(from_voidp uint16_t (to_voidp (bytes +@ 12))) = 3
    then (
      let payload = string_from_ptr (bytes +@ 14) ~length:3 in
      if String.equal payload (Atomic.get expected)
      then ignore (Atomic.compare_and_set received None (Some at)))
  in
  let src = endpoint client "midipatch benchmark source" make_src in
  let dst =
    endpoint client "midipatch benchmark sink" (fun c n ->
      make_dst c n (retain receive) null)
  in
  let check_send, stop =
    match backend with
    | System_thru ->
      let id = connect src dst in
      (fun () -> Ok ()), fun () -> disconnect id
    | Ocaml_callback ->
      let relay = Relay.create session ~monitor:true in
      Relay.connect relay src dst;
      ( (fun () -> Result.map (Relay.drain relay) ~f:Fn.ignore)
      , fun () -> Relay.disconnect relay src dst )
  in
  let sample index =
    let open Lwt.Infix in
    let message = Probe.message index in
    let packet = allocate_n char ~count:512 |> to_voidp in
    let pos = start_packet packet in
    if
      is_null
        (add_packet
           packet
           (Unsigned.Size_t.of_int 512)
           pos
           Unsigned.UInt64.zero
           (Unsigned.Size_t.of_int 3)
           message)
    then Lwt.return (Or_error.error_string "MIDIPacketListAdd")
    else (
      Atomic.set expected message;
      Atomic.set received None;
      let before = timestamp () in
      check "MIDIReceived" (inject src packet);
      let rec wait remaining =
        Option.map (Atomic.get received) ~f:(fun at ->
          Lwt_result.return (Int64.to_float Int64.(at - before) /. 1000.))
        |> Option.value_or_thunk ~default:(fun () ->
          if remaining = 0
          then Lwt_result.fail (Error.of_string "Нет ответа CoreMIDI")
          else Lwt_unix.sleep 0.001 >>= fun () -> wait (remaining - 1))
      in
      Lwt.map
        (fun result -> Or_error.map2 (check_send ()) result ~f:(fun () delay -> delay))
        (wait 500))
  in
  sample, stop

let with_probe backend f =
  Session.with_session (fun session ->
    Session.scoped (fun () -> create session backend) f)
