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
  }

let acquire () =
  let module B = Bindings.Make () in
  let client =
    B.endpoint () "midipatch" (fun () name -> B.client_create name null null)
  in
  (* Keep Ctypes closures alive until client disposal, even if startup fails. *)
  let callbacks = ref [] in
  let retain fn =
    callbacks := fn :: !callbacks;
    fn
  in
  ( { api = (module B : Api); client; retain }
  , fun () ->
      let code = B.client_dispose client in
      ignore (Stdlib.Sys.opaque_identity !callbacks);
      B.check "MIDIClientDispose" code )

let with_session f = scoped acquire f
