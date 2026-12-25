open Base
open Ctypes

let scoped acquire f =
  let open Lwt.Infix in
  match Or_error.try_with acquire with
  | Error e -> Lwt.return (Error e)
  | Ok (resource, close) ->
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
    >|= fun result ->
    (match result, !status with
     | Error a, Error b -> Error (Error.of_list [ a; b ])
     | _, Error e -> Error e
     | r, Ok () -> r)
;;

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
  (* Замыкания Ctypes должны жить до отключения клиента, включая отказы запуска. *)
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
;;

let with_session f = scoped acquire f
