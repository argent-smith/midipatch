(** Dynamic macOS bindings. Native references are scoped to a session. Pointer
    arguments must remain valid for the duration of each foreign call. *)

open Base
module Locale = Patch_domain.Locale
open Ctypes

(** Resolve system symbols when a client is requested so offline validation can run
    without opening either framework. *)
module Make () = struct
  (** Open the named system framework and resolve its symbols eagerly. *)
  let framework name =
    Dl.dlopen
      ~filename:("/System/Library/Frameworks/" ^ name ^ ".framework/" ^ name)
      ~flags:[ Dl.RTLD_NOW ]

  (** CoreMIDI library handle shared by the client and port operations. *)
  let core = framework "CoreMIDI"

  (** Core Foundation handle used for strings, data and run-loop delivery. *)
  let cf = framework "CoreFoundation"

  (** Resolve a CoreMIDI function with the supplied Ctypes signature. *)
  let bind n t = Foreign.foreign ~from:core n t

  (** Resolve a Core Foundation function with the supplied Ctypes signature. *)
  let foundation n t = Foreign.foreign ~from:cf n t

  (** Opaque pointer type for native objects and callback context. *)
  let obj = ptr void

  (** [check operation status] raises [Failure] with the operation and nonzero native
      status. *)
  let check where code = if code <> 0 then failwith (Printf.sprintf "%s (%d)" where code)

  (** Release one owned Core Foundation reference. *)
  let release = foundation "CFRelease" (obj @-> returning void)

  (** Core Foundation encoding identifier used for endpoint display names. *)
  let utf8 = 0x08000100

  (** Create an owned string from a null-terminated UTF-8 argument. *)
  let create_string =
    foundation "CFStringCreateWithCString" (obj @-> string @-> int @-> returning obj)

  (** Copy encoded text into a caller-owned buffer. A false result indicates
      conversion failure. *)
  let get_string =
    foundation "CFStringGetCString" (obj @-> ptr char @-> long @-> int @-> returning bool)

  (** Pass an owned, non-null reference to a callback and release it on every exit
      path. Never pass a borrowed constant. *)
  let with_cf v f =
    if is_null v then failwith Locale.(get null_object);
    Exn.protect ~finally:(fun () -> release v) ~f:(fun () -> f v)

  (** Register an optional topology notification callback. Retain the closure until
      client disposal. *)
  let client_create =
    let notify = Foreign.funptr_opt ~runtime_lock:true (obj @-> obj @-> returning void) in
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIClientCreate"
      (obj @-> notify @-> obj @-> ptr int @-> returning int)

  (** Allow pending native callbacks to acquire the OCaml runtime while disposal
      waits. *)
  let client_dispose =
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIClientDispose"
      (int @-> returning int)

  (** Service the default run-loop mode with zero timeout on the creating thread. *)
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

  (** Borrowed key for the display name used by configuration matching. *)
  let display = Foreign.foreign_value ~from:core "kMIDIPropertyDisplayName" obj

  (** Retrieve a string property through an output pointer. Release the returned
      object after conversion. *)
  let property =
    bind "MIDIObjectGetStringProperty" (int @-> obj @-> ptr obj @-> returning int)

  (** Copy the display name into an OCaml string before releasing the native
      property. *)
  let name id =
    let value = allocate obj null in
    check "MIDIObjectGetStringProperty" (property id !@display value);
    with_cf !@value (fun s ->
      let buf = allocate_n char ~count:4096 in
      if not (get_string s buf (Signed.Long.of_int 4096) utf8)
      then failwith Locale.(get read_name);
      coerce (ptr char) string buf)

  (** Build a fresh enumeration function for the requested endpoint direction.
      Indices are local to the current enumeration. *)
  let enumerate kind =
    let count = bind ("MIDIGetNumberOf" ^ kind ^ "s") (void @-> returning size_t) in
    let get = bind ("MIDIGet" ^ kind) (size_t @-> returning int) in
    fun () ->
      List.init
        (Unsigned.Size_t.to_int (count ()))
        ~f:(fun i -> get (Unsigned.Size_t.of_int i))

  (** Enumerate readable references without looking up their names. *)
  let source_ids = enumerate "Source"

  (** Enumerate writable references without looking up their names. *)
  let destination_ids = enumerate "Destination"

  (** Borrowed property key used to probe a potentially stale source. *)
  let unique_id = Foreign.foreign_value ~from:core "kMIDIPropertyUniqueID" obj

  (** Read an integer property into caller-provided storage. *)
  let integer_property =
    bind "MIDIObjectGetIntegerProperty" (int @-> obj @-> ptr int @-> returning int)

  (** Check disappearance after a failed detach. Treat an absent reference or a
      unique-ID lookup returning -50 as evidence that the source is gone. *)
  let source_gone id =
    poll_changes ();
    (not (List.mem (source_ids ()) id ~equal:Int.equal))
    || integer_property id !@unique_id (allocate int 0) = -50

  (** Pair each reference with its display name. Propagate a failed lookup to the
      snapshot owner. *)
  let named ids = List.map (ids ()) ~f:(fun id -> name id, id)

  (** Read current names and references for MIDI sources. *)
  let sources () = named source_ids

  (** Read current names and references for MIDI destinations. *)
  let destinations () = named destination_ids

  (* The macOS SDK MIDIThruConnectionParams layout has eight endpointRef/uniqueID
     pairs per direction, followed by the channel map, transforms and filters. *)

  (** Opaque C layout for a fixed-size Thru configuration without trailing
      variable-length maps. *)
  type params

  (** Register the native fields in ABI order before sealing the structure. *)
  let params : params structure typ = structure "MIDIThruConnectionParams"

  (** Native structure version initialized by CoreMIDI. *)
  let _version = field params "version" int

  (** Number of populated input pairs. The router uses one. *)
  let ns = field params "numSources" int

  (** Eight source reference and unique ID pairs in native order. *)
  let src = field params "sources" (array 16 int)

  (** Number of populated output pairs. The router uses one. *)
  let nd = field params "numDestinations" int

  (** Eight destination reference and unique ID pairs in native order. *)
  let dst = field params "destinations" (array 16 int)

  (** One mapping byte for each of the sixteen MIDI channels. *)
  let _channels = field params "channelMap" (array 16 uint8_t)

  (** Native note and velocity range bytes. *)
  let _limits = field params "limits" (array 4 uint8_t)

  (** Storage for the fixed-width native transformation descriptors. *)
  let _transforms = field params "transforms" (array 12 uint16_t)

  (** Filter flags and reserved bytes kept at their initialized defaults. *)
  let _filters = field params "filters" (array 8 uint8_t)

  (** Final counts and reserved words before variable-length data. *)
  let _counts = field params "counts" (array 6 uint16_t)

  let () = seal params

  (** Initialize the fixed fields with native defaults before setting endpoint pairs. *)
  let init = bind "MIDIThruConnectionParamsInitialize" (ptr params @-> returning void)

  (** Copy the native parameters into an owned data object. *)
  let data = foundation "CFDataCreate" (obj @-> obj @-> long @-> returning obj)

  (** Write a new Thru handle into the output cell. *)
  let create = bind "MIDIThruConnectionCreate" (obj @-> obj @-> ptr int @-> returning int)

  (** Return the native status of a Thru release. *)
  let dispose = bind "MIDIThruConnectionDispose" (int @-> returning int)

  (** Initialize native defaults, set one endpoint per direction, then copy the
      structure into owned data. A null owner creates a temporary connection. *)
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

  (** Dispose of the supplied system Thru handle and check its status. *)
  let disconnect id = check "MIDIThruConnectionDispose" (dispose id)

  (** Read a system clock by numeric clock identifier. *)
  let now = Foreign.foreign "clock_gettime_nsec_np" (int @-> returning uint64_t)

  (** Read monotonic nanoseconds for the virtual benchmark. Live packet timestamps
      use a separate conversion from native ticks. *)
  let timestamp () = Unsigned.UInt64.to_int64 (now 6)

  (** Register foreign MIDI threads and acquire the runtime before entering the OCaml
      callback. The session keeps the closure alive. *)
  let read_proc =
    Foreign.funptr
      ~runtime_lock:true
      ~thread_registration:true
      (obj @-> obj @-> obj @-> returning void)

  (** Create a virtual source for injecting benchmark packets. *)
  let make_src = bind "MIDISourceCreate" (int @-> obj @-> ptr int @-> returning int)

  (** Create a virtual destination with a receive callback. *)
  let make_dst =
    bind
      "MIDIDestinationCreate"
      (int @-> obj @-> read_proc @-> obj @-> ptr int @-> returning int)

  (** Create an input port to which multiple external sources can be attached. *)
  let make_in =
    bind
      "MIDIInputPortCreate"
      (int @-> obj @-> read_proc @-> obj @-> ptr int @-> returning int)

  (** Create an output port shared across sends to named destinations. *)
  let make_out = bind "MIDIOutputPortCreate" (int @-> obj @-> ptr int @-> returning int)

  (** Release the runtime lock while disconnecting a source. The caller decides how
      to handle a vanished endpoint. *)
  let detach =
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIPortDisconnectSource"
      (int @-> int @-> returning int)

  (* Connecting can wait for an in-flight read callback, which needs the OCaml domain
     lock. Only native handles and an opaque tag cross here. *)

  (** Subscribe with a caller-provided context tag passed back to the read procedure. *)
  let attach =
    Foreign.foreign
      ~from:core
      ~release_runtime_lock:true
      "MIDIPortConnectSource"
      (int @-> int @-> obj @-> returning int)

  (** Forward a packet list through an output port to a destination. *)
  let send = bind "MIDISend" (int @-> int @-> obj @-> returning int)

  (** Publish a packet list from a virtual source to its subscribers. *)
  let inject = bind "MIDIReceived" (int @-> obj @-> returning int)

  (** Initialize caller-owned storage and return the first packet position. *)
  let start_packet = bind "MIDIPacketListInit" (obj @-> returning obj)

  (** Append timestamped bytes within the supplied capacity. A null result indicates
      that the append failed. *)
  let add_packet =
    bind
      "MIDIPacketListAdd"
      (obj @-> size_t @-> obj @-> uint64_t @-> size_t @-> string @-> returning obj)

  (** [endpoint client label create] owns the temporary name and output cell. Return
      the new reference only after checking the creation status. *)
  let endpoint client label create =
    let id = allocate int 0 in
    with_cf (create_string null label utf8) (fun n -> check label (create client n id));
    !@id
end
