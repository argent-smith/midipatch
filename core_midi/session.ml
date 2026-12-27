(** Manage the lifetime of a MIDI client and every OCaml closure passed to its native
    ports. *)

open Base
open Ctypes

(** [scoped acquire f] expects a resource paired with its close function. Combine
    ordinary operation and cleanup errors. If [f] raises, attempt cleanup and
    propagate the original exception. *)
let scoped acquire f =
  let open Or_error.Monad_infix in
  Or_error.try_with acquire
  >>= fun (resource, close) ->
  let status = ref (Ok ()) in
  let result =
    Stdlib.Fun.protect
      (fun () -> f resource)
      ~finally:(fun () -> status := Or_error.try_with close)
  in
  Or_error.map2 result !status ~f:(fun value () -> value)

(** The native operations instantiated for a session, loaded only when a client is
    acquired. See {!Bindings.Make} for the contract of each operation in this
    inferred signature. *)
module type Api = module type of Bindings.Make ()

(** Foreign read procedure receiving the packet list, port context and source
    context, in that order. *)
type callback = unit ptr -> unit ptr -> unit ptr -> unit

(** [retain] roots a callback for the client lifetime. [changed] pumps notifications
    and consumes the pending flag. *)
type t =
  { api : (module Api) (** System symbols for this client. *)
  ; client : int (** Native client reference. *)
  ; retain : callback -> callback
    (** Keep a foreign closure alive until client disposal. *)
  ; changed : unit -> bool
    (** Pump the creating thread’s run loop and consume the notification flag. *)
  }

(** Coalesce setup, object, property and Thru changes. Defer enumeration to the
    router to avoid re-entering CoreMIDI from the notification handler. *)
let notifications ~watch pump =
  (* MIDINotifyProc runs on the creating thread's CFRunLoop. Coalesce setup,
     add/remove and property changes without enumerating in C. *)
  let pending = Atomic.make false in
  let notify message _ =
    if not (is_null message)
    then (
      match !@(from_voidp int message) with
      | 1 | 2 | 3 | 4 | 7 -> Atomic.set pending true
      | _ -> ())
  in
  let callback = Option.some_if watch notify in
  let changed () =
    pump ();
    Atomic.exchange pending false
  in
  callback, changed

(** Create the client and return its disposer. Keep read and notification closures
    reachable until native disposal returns. *)
let acquire ~watch () =
  let module B = Bindings.Make () in
  let callback, changed = notifications ~watch B.poll_changes in
  let client =
    B.endpoint () "midipatch" (fun () name -> B.client_create name callback null)
  in
  (* Keep Ctypes closures alive until client disposal, even if startup fails. *)
  let callbacks = ref [] in
  let retain fn =
    callbacks := fn :: !callbacks;
    fn
  in
  ( { api = (module B : Api); client; retain; changed }
  , fun () ->
      let code = B.client_dispose client in
      ignore (Stdlib.Sys.opaque_identity (callback, !callbacks));
      B.check "MIDIClientDispose" code )

(** [with_session ~watch f] brackets [f] with client ownership. Notifications are
    disabled unless explicitly requested. *)
let with_session ?(watch = false) f = scoped (acquire ~watch) f
