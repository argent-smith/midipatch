(** Compare the production iterator with a list built by the host SDK. *)
open Base

module B = Bindings.Make ()

let native_layout () =
  let expected = [ 1L, "\xF8"; 2L, "\x90\x3C\x60"; 3L, "\xC0\x01" ] in
  (* Even a misaligned decoder reading a full uint16 length stays in bounds. *)
  let capacity = 3 * 65552 in
  let packets = Ctypes.(allocate_n char ~count:capacity |> to_voidp) in
  let size = Unsigned.Size_t.of_int in
  let append pos (ticks, data) =
    let stamp = Unsigned.UInt64.of_int64 ticks in
    let next =
      B.add_packet packets (size capacity) pos stamp (size (String.length data)) data
    in
    if Ctypes.is_null next then Alcotest.fail "MIDIPacketListAdd";
    next
  in
  ignore (List.fold expected ~init:(B.start_packet packets) ~f:append);
  let seen = ref [] in
  Packet.iter packets ~f:(fun stamp data -> seen := (stamp, data) :: !seen);
  Alcotest.(check (list (pair int64 string))) Architecture.name expected (List.rev !seen)

let () =
  Alcotest.run
    "CoreMIDI"
    [ "packets", [ Alcotest.test_case "native stride" `Quick native_layout ] ]
