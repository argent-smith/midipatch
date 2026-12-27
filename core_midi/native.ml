(** A blocking Core Foundation owner. This module never suspends an Eio fiber. *)

module Make () = struct
  open Base
  open Ctypes
  module B = Bindings.Make ()

  let current = B.foundation "CFRunLoopGetCurrent" (void @-> returning B.obj)
  let mode = Foreign.foreign_value ~from:B.cf "kCFRunLoopDefaultMode" B.obj
  let wake = B.foundation "CFRunLoopWakeUp" (B.obj @-> returning void)
  let stop = B.foundation "CFRunLoopStop" (B.obj @-> returning void)
  let signal = B.foundation "CFRunLoopSourceSignal" (B.obj @-> returning void)
  let invalidate = B.foundation "CFRunLoopSourceInvalidate" (B.obj @-> returning void)

  let run =
    Foreign.foreign
      ~from:B.cf
      ~release_runtime_lock:true
      "CFRunLoopRun"
      (void @-> returning void)

  let add =
    B.foundation "CFRunLoopAddSource" (B.obj @-> B.obj @-> B.obj @-> returning void)

  (** Version zero uses an info pointer and seven optional callback pointers
    before perform. All unused fields are explicitly null. *)
  type context

  let context : context structure typ = structure "CFRunLoopSourceContext"
  let version = field context "version" long
  let unused = field context "unused" (array 8 B.obj)

  let perform =
    field context "perform" (Foreign.funptr ~runtime_lock:true (B.obj @-> returning void))

  let () = seal context

  let create =
    B.foundation
      "CFRunLoopSourceCreate"
      (B.obj @-> long @-> ptr context @-> returning B.obj)

  let with_stop_source loop f =
    let ctx = make context in
    let on_stop _ = stop loop in
    setf ctx version Signed.Long.zero;
    for i = 0 to 7 do
      CArray.set (getf ctx unused) i null
    done;
    setf ctx perform on_stop;
    B.with_cf
      (create null Signed.Long.zero (addr ctx))
      (fun source ->
         let request () =
           signal source;
           wake loop
         in
         Stdlib.Fun.protect
           (fun () ->
              add loop source !@mode;
              f request)
           ~finally:(fun () ->
             invalidate source;
             ignore (Stdlib.Sys.opaque_identity (on_stop, ctx))))

  let with_client label callback f =
    let id = B.endpoint () label (fun () name -> B.client_create name callback null) in
    Stdlib.Fun.protect
      (fun () -> f id)
      ~finally:(fun () ->
        let status = B.client_dispose id in
        ignore (Stdlib.Sys.opaque_identity callback);
        B.check "MIDIClientDispose" status)

  (** Run this before creating any other MIDI client in the process. *)
  let with_observer ~notify f =
    let loop = current () in
    let callback message _ =
      if not (is_null message)
      then (
        match !@(from_voidp int message) with
        | 1 | 2 | 3 | 4 | 7 -> notify (ptr_compare loop (current ()) = 0)
        | _ -> ())
    in
    with_client "midipatch run-loop observer" (Some callback) (fun _ -> f loop)

  let watch ~notify ~serve =
    with_observer ~notify (fun loop ->
      with_stop_source loop (fun stop -> serve ~stop ~run))
end
