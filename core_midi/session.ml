open Base
open Ctypes

let scoped acquire f =
  let open Lwt_result.Infix in
  Lwt_result.lift (Or_error.try_with acquire)
  >>= fun (resource, close) ->
  let open Lwt.Infix in
  let status = ref (Ok ()) in
  Lwt.finalize
    (fun () ->
       Lwt.catch
         (fun () -> f resource)
         (function
           | Lwt.Canceled -> Lwt.fail Lwt.Canceled
           | exn -> Lwt.return (Or_error.of_exn exn)))
    (fun () ->
       status := Or_error.try_with close;
       Lwt.return_unit)
  >|= fun result -> Or_error.map2 result !status ~f:(fun value () -> value)

module type Api = module type of Bindings.Make ()

type callback = unit ptr -> unit ptr -> unit ptr -> unit

type t =
  { api : (module Api)
  ; client : int
  ; retain : callback -> callback
  ; changed : unit -> bool
  }

let notifications ~watch pump =
  (* MIDINotifyProc runs on the creating thread's CFRunLoop. Coalesce
     setup, add/remove and property changes without enumerating in C. *)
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

let with_session ?(watch = false) f = scoped (acquire ~watch) f
