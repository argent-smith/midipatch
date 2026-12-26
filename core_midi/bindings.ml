open Base
open Ctypes

(* Load bindings only for commands that use CoreMIDI. *)
module Make () = struct
  let framework name =
    Dl.dlopen
      ~filename:("/System/Library/Frameworks/" ^ name ^ ".framework/" ^ name)
      ~flags:[ Dl.RTLD_NOW ]

  let core = framework "CoreMIDI"
  let cf = framework "CoreFoundation"
  let bind n t = Foreign.foreign ~from:core n t
  let foundation n t = Foreign.foreign ~from:cf n t
  let obj = ptr void
  let check where code = if code <> 0 then failwith (Printf.sprintf "%s (%d)" where code)
  let release = foundation "CFRelease" (obj @-> returning void)
  let utf8 = 0x08000100

  let create_string =
    foundation "CFStringCreateWithCString" (obj @-> string @-> int @-> returning obj)

  let get_string =
    foundation "CFStringGetCString" (obj @-> ptr char @-> long @-> int @-> returning bool)

  let with_cf v f =
    if is_null v then failwith "Пустой объект CoreFoundation";
    Exn.protect ~finally:(fun () -> release v) ~f:(fun () -> f v)

  let client_create =
    let notify = Foreign.funptr_opt ~runtime_lock:true (obj @-> obj @-> returning void) in
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIClientCreate"
      (obj @-> notify @-> obj @-> ptr int @-> returning int)

  let client_dispose =
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIClientDispose"
      (int @-> returning int)

  (* Deliver pending endpoint changes on the MIDI client's creation thread. *)
  let poll_changes =
    let mode = Foreign.foreign_value ~from:cf "kCFRunLoopDefaultMode" obj in
    let run =
      Foreign.foreign
        ~from:cf
        ~release_runtime_lock:true
        "CFRunLoopRunInMode"
        (obj @-> double @-> uint8_t @-> returning int)
    in
    fun () -> ignore (run !@mode 0. Unsigned.UInt8.zero)

  let display = Foreign.foreign_value ~from:core "kMIDIPropertyDisplayName" obj

  let property =
    bind "MIDIObjectGetStringProperty" (int @-> obj @-> ptr obj @-> returning int)

  let name id =
    let value = allocate obj null in
    check "MIDIObjectGetStringProperty" (property id !@display value);
    with_cf !@value (fun s ->
      let buf = allocate_n char ~count:4096 in
      if not (get_string s buf (Signed.Long.of_int 4096) utf8)
      then failwith "Ошибка чтения имени";
      coerce (ptr char) string buf)

  let enumerate kind =
    let count = bind ("MIDIGetNumberOf" ^ kind ^ "s") (void @-> returning size_t) in
    let get = bind ("MIDIGet" ^ kind) (size_t @-> returning int) in
    fun () ->
      List.init
        (Unsigned.Size_t.to_int (count ()))
        ~f:(fun i -> get (Unsigned.Size_t.of_int i))

  let source_ids = enumerate "Source"
  let destination_ids = enumerate "Destination"
  let unique_id = Foreign.foreign_value ~from:core "kMIDIPropertyUniqueID" obj

  let integer_property =
    bind "MIDIObjectGetIntegerProperty" (int @-> obj @-> ptr int @-> returning int)

  (* A disappearing source can still be in the cached endpoint list. *)
  let source_gone id =
    poll_changes ();
    (not (List.mem (source_ids ()) id ~equal:Int.equal))
    || integer_property id !@unique_id (allocate int 0) = -50

  let named ids = List.map (ids ()) ~f:(fun id -> name id, id)
  let sources () = named source_ids
  let destinations () = named destination_ids

  (* The macOS SDK MIDIThruConnectionParams layout has eight endpointRef/uniqueID
     pairs per direction, followed by the channel map, transforms and filters. *)
  type params

  let params : params structure typ = structure "MIDIThruConnectionParams"
  let _version = field params "version" int
  let ns = field params "numSources" int
  let src = field params "sources" (array 16 int)
  let nd = field params "numDestinations" int
  let dst = field params "destinations" (array 16 int)
  let _channels = field params "channelMap" (array 16 uint8_t)
  let _limits = field params "limits" (array 4 uint8_t)
  let _transforms = field params "transforms" (array 12 uint16_t)
  let _filters = field params "filters" (array 8 uint8_t)
  let _counts = field params "counts" (array 6 uint16_t)
  let () = seal params
  let init = bind "MIDIThruConnectionParamsInitialize" (ptr params @-> returning void)
  let data = foundation "CFDataCreate" (obj @-> obj @-> long @-> returning obj)
  let create = bind "MIDIThruConnectionCreate" (obj @-> obj @-> ptr int @-> returning int)
  let dispose = bind "MIDIThruConnectionDispose" (int @-> returning int)

  let connect source destination =
    let p = make params in
    init (addr p);
    setf p ns 1;
    setf p nd 1;
    CArray.set (getf p src) 0 source;
    CArray.set (getf p dst) 0 destination;
    let payload = data null (to_voidp (addr p)) (Signed.Long.of_int (sizeof params)) in
    with_cf payload (fun d ->
      let conn = allocate int 0 in
      check "MIDIThruConnectionCreate" (create null d conn);
      !@conn)

  let disconnect id = check "MIDIThruConnectionDispose" (dispose id)
  let now = Foreign.foreign "clock_gettime_nsec_np" (int @-> returning uint64_t)
  let timestamp () = Unsigned.UInt64.to_int64 (now 6)

  let read_proc =
    Foreign.funptr
      ~runtime_lock:true
      ~thread_registration:true
      (obj @-> obj @-> obj @-> returning void)

  let make_src = bind "MIDISourceCreate" (int @-> obj @-> ptr int @-> returning int)

  let make_dst =
    bind
      "MIDIDestinationCreate"
      (int @-> obj @-> read_proc @-> obj @-> ptr int @-> returning int)

  let make_in =
    bind
      "MIDIInputPortCreate"
      (int @-> obj @-> read_proc @-> obj @-> ptr int @-> returning int)

  let make_out = bind "MIDIOutputPortCreate" (int @-> obj @-> ptr int @-> returning int)

  let detach =
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIPortDisconnectSource"
      (int @-> int @-> returning int)

  (* Connecting can wait for an in-flight read callback, which needs the
     OCaml domain lock. Only native handles and an opaque tag cross here. *)
  let attach =
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIPortConnectSource"
      (int @-> int @-> obj @-> returning int)

  let send = bind "MIDISend" (int @-> int @-> obj @-> returning int)
  let inject = bind "MIDIReceived" (int @-> obj @-> returning int)
  let start_packet = bind "MIDIPacketListInit" (obj @-> returning obj)

  let add_packet =
    bind
      "MIDIPacketListAdd"
      (obj @-> size_t @-> obj @-> uint64_t @-> size_t @-> string @-> returning obj)

  let endpoint client label create =
    let id = allocate int 0 in
    with_cf (create_string null label utf8) (fun n -> check label (create client n id));
    !@id
end
