(** Single-consumer, coalescing bridge from the native owner to Eio. *)

module Make () = struct
  module Native = Native.Make ()
  open Base
  module Locale = Patch_domain.Locale

  type t =
    { wake : Eio.Semaphore.t
    ; pending : int64 option Atomic.t
    ; callbacks : int Atomic.t
    ; wrong_loop : bool Atomic.t
    }

  let create () =
    { wake = Eio.Semaphore.make 0
    ; pending = Atomic.make None
    ; callbacks = Atomic.make 0
    ; wrong_loop = Atomic.make false
    }

  (** A pending token means the consumer must take a fresh snapshot. *)
  let notify t owner =
    if not owner then Atomic.set t.wrong_loop true;
    Atomic.incr t.callbacks;
    let at = Native.B.timestamp () in
    if Atomic.compare_and_set t.pending None (Some at) then Eio.Semaphore.release t.wake

  let await t =
    Eio.Semaphore.acquire t.wake;
    let at = Atomic.exchange t.pending None in
    if Atomic.get t.wrong_loop then failwith Locale.(get wrong_loop);
    Option.value_exn at

  (** Serialize stop requests with source invalidation. The lock is never
    taken by the notification callback or held across an Eio suspension. *)
  let with_watcher mgr f =
    let t = create () in
    let ready, publish = Eio.Promise.create () in
    let lock = Stdlib.Mutex.create () in
    let stopping = ref false
    and request = ref Fn.ignore in
    let locked fn = Stdlib.Mutex.protect lock fn in
    let shutdown () =
      locked (fun () ->
        stopping := true;
        !request ())
    in
    let serve ~stop ~run =
      let start =
        locked (fun () ->
          request := stop;
          not !stopping)
      in
      Stdlib.Fun.protect
        (fun () ->
           Eio.Promise.resolve publish ();
           if start then run ();
           if not (locked (fun () -> !stopping)) then failwith Locale.(get early_exit))
        ~finally:(fun () -> locked (fun () -> request := Fn.ignore))
    in
    let owner () =
      Eio.Domain_manager.run_raw mgr (fun () -> Native.watch ~notify:(notify t) ~serve)
    in
    Eio.Switch.run (fun sw ->
      Eio.Fiber.fork ~sw owner;
      Stdlib.Fun.protect
        (fun () ->
           Eio.Promise.await ready;
           f t)
        ~finally:shutdown)
end

let with_watcher mgr f =
  let module Watch = Make () in
  Watch.with_watcher mgr (fun t -> f (fun () -> ignore (Watch.await t)))
