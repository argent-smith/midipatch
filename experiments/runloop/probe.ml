(** Virtual topology and packet tests. No system Thru connections. *)

open Base
module Bridge = Bridge.Make ()
module Native = Bridge.Native
module B = Native.B

let ms start stop = Int64.to_float Int64.(stop - start) /. 1e6
let elapsed start = ms start (B.timestamp ())
let dispose = B.bind "MIDIEndpointDispose" Ctypes.(int @-> returning int)
let discard _ _ _ = ()

type timing =
  { native : float
  ; notify : float
  ; resume : float
  ; total : float
  }

let report label samples =
  let s = Patch_domain.Statistics.summarize samples |> Or_error.ok_exn in
  Stdio.printf
    "%s n=%d, мс p50 %.4f p95 %.4f max %.4f\n%!"
    label
    (List.length samples)
    s.p50
    s.p95
    s.maximum

(** Ignore stale wake-ups. Only a snapshot containing the expected
    reference state after a fresh notification completes a transition. *)
let rec observe await ids id present started =
  let at = await () in
  let resumed = B.timestamp () in
  if Int64.(at >= started) && Bool.equal (List.mem (ids ()) id ~equal:Int.equal) present
  then at, resumed
  else observe await ids id present started

let transition clock await ids present change =
  let started = B.timestamp () in
  let id = change () in
  let native = elapsed started in
  let at, resumed =
    Eio.Time.with_timeout_exn clock 3. (fun () -> observe await ids id present started)
  in
  id, { native; notify = ms started at; resume = ms at resumed; total = elapsed started }

let series clock await cycles label ids create =
  let cycle _ =
    let change = transition clock await ids in
    let id, added = change true create in
    let _, removed =
      change false (fun () ->
        B.check "MIDIEndpointDispose" (dispose id);
        id)
    in
    added, removed
  in
  let add, remove = List.init cycles ~f:cycle |> List.unzip in
  report (label ^ " +") (List.map add ~f:(fun t -> t.total));
  report (label ^ " -") (List.map remove ~f:(fun t -> t.total));
  add @ remove

let exercise clock await cycles client =
  let prefix = Printf.sprintf "MP-CF-%Ld" (B.timestamp ()) in
  let src () = B.endpoint client (prefix ^ "-in") B.make_src in
  let dst () =
    B.endpoint client (prefix ^ "-out") (fun c n -> B.make_dst c n discard Ctypes.null)
  in
  let run = series clock await cycles in
  let sources = run "IN" B.source_ids src in
  let destinations = run "OUT" B.destination_ids dst in
  let samples = sources @ destinations in
  report "Вызов CoreMIDI" (List.map samples ~f:(fun t -> t.native));
  report "Начало → callback" (List.map samples ~f:(fun t -> t.notify));
  report "Callback → Eio" (List.map samples ~f:(fun t -> t.resume));
  report "Начало → снимок" (List.map samples ~f:(fun t -> t.total))

(** A control run uses the same process, endpoint sequence and snapshot
    check, but services the observer on the Eio thread every 100 ms. *)
let with_poll clock f =
  let bridge = Bridge.create () in
  let rec await () =
    Eio.Time.sleep clock 0.1;
    B.poll_changes ();
    if Eio.Semaphore.get_value bridge.wake > 0 then Bridge.await bridge else await ()
  in
  Native.with_observer ~notify:(Bridge.notify bridge) (fun _ -> f bridge await)

(** Delay consumption during a burst to exercise the one-token invariant.
    The sleeps belong to the test producer, never to the event bridge. *)
let burst env =
  let clock = Eio.Stdenv.clock env in
  let check (bridge : Bridge.t) ids present =
    Eio.Time.sleep clock 0.6;
    let tokens = Eio.Semaphore.get_value bridge.wake in
    if tokens > 1 then failwith "Лишние пробуждения";
    ignore (Eio.Time.with_timeout_exn clock 3. (fun () -> Bridge.await bridge));
    let live = B.source_ids () in
    let matches id = Bool.equal present (List.mem live id ~equal:Int.equal) in
    if not (List.for_all ids ~f:matches) then failwith "Неполный снимок";
    Stdio.printf
      "%s %d, уведомлений всего %d, ожидающих сигналов %d\n%!"
      (if present then "Создано" else "Удалено")
      (List.length ids)
      (Atomic.get bridge.callbacks)
      tokens
  in
  let batch bridge client =
    let prefix = B.timestamp () in
    let ids =
      List.init 8 ~f:(fun i ->
        B.endpoint client (Printf.sprintf "MP-CF-%Ld-%d" prefix i) B.make_src)
    in
    check bridge ids true;
    List.iter ids ~f:(fun id -> B.check "MIDIEndpointDispose" (dispose id));
    check bridge ids false
  in
  Bridge.with_watcher (Eio.Stdenv.domain_mgr env) (fun bridge ->
    Native.with_client "midipatch batch" None (batch bridge))

let check_idle clock (bridge : Bridge.t) =
  Eio.Time.sleep clock 0.4;
  let before = Atomic.get bridge.callbacks in
  Eio.Time.sleep clock 1.;
  Stdio.printf
    "Уведомления %d, за секунду простоя %d\n%!"
    before
    (Atomic.get bridge.callbacks - before);
  if Atomic.get bridge.wrong_loop then failwith "Чужой CFRunLoop"

let measure env cycles poll =
  let clock = Eio.Stdenv.clock env in
  let test (bridge : Bridge.t) await =
    Native.with_client "midipatch virtual test" None (exercise clock await cycles);
    if not poll then check_idle clock bridge;
    B.timestamp ()
  in
  let finish =
    if poll
    then with_poll clock test
    else
      Bridge.with_watcher (Eio.Stdenv.domain_mgr env) (fun t ->
        test t (fun () -> Bridge.await t))
  in
  Stdio.printf "Остановка %.3f мс\n%!" (elapsed finish)

(** Cancel the consumer while the owner is blocked inside Core Foundation. *)
let cancel env =
  let ready, signal = Eio.Promise.create () in
  let watcher () =
    Bridge.with_watcher (Eio.Stdenv.domain_mgr env) (fun bridge ->
      Eio.Promise.resolve signal ();
      let rec wait () =
        ignore (Bridge.await bridge);
        wait ()
      in
      wait ())
  in
  let trigger () =
    Eio.Promise.await ready;
    Eio.Time.sleep (Eio.Stdenv.clock env) 0.1;
    B.timestamp ()
  in
  let started = Eio.Fiber.first watcher trigger in
  Stdio.printf "Отмена и завершение домена %.3f мс\n%!" (elapsed started)

(** Print a private route before creating its endpoints. A second process
    can observe two hotplug cycles without opening physical connections. *)
let pair env =
  let sleep = Eio.Time.sleep (Eio.Stdenv.clock env) in
  let prefix = Printf.sprintf "MP-CF-%Ld" (B.timestamp ()) in
  Stdio.printf
    {|{"devices":{"a":"%s-in","b":"%s-out"},"routes":[{"from":"a","to":["b"]}]}
%!|}
    prefix
    prefix;
  let cycle client =
    sleep 1.;
    let src = B.endpoint client (prefix ^ "-in") B.make_src in
    let dst =
      B.endpoint client (prefix ^ "-out") (fun c n -> B.make_dst c n discard Ctypes.null)
    in
    sleep 1.;
    List.iter [ src; dst ] ~f:(fun id -> B.check "MIDIEndpointDispose" (dispose id))
  in
  Native.with_client "midipatch fixture" None (fun client ->
    cycle client;
    cycle client)

(** Allocate a reusable one-byte Clock packet for a virtual source. *)
let make_pulse () =
  let absolute =
    Ctypes.(Foreign.foreign "mach_absolute_time" (void @-> returning uint64_t))
  in
  let packet = Ctypes.(allocate_n char ~count:512 |> to_voidp) in
  let pulse id =
    let size = Unsigned.Size_t.of_int in
    let pos = B.start_packet packet in
    if Ctypes.is_null (B.add_packet packet (size 512) pos (absolute ()) (size 1) "\xF8")
    then failwith "MIDIPacketListAdd";
    B.check "MIDIReceived" (B.inject id packet)
  in
  pulse

(** Synchronize with the real router's plain log, including the offline
    transition. The caller bounds the lifetime of the whole fixture. *)
let rec wait_until sleep ready =
  if not (ready ())
  then (
    sleep 0.05;
    wait_until sleep ready)

(** The packed packet list starts with a count, then eight timestamp bytes
    and a two-byte payload length. Reject batched or multi-byte messages. *)
let count_clock count packets _ _ =
  let bytes = Ctypes.from_voidp Ctypes.char packets in
  let valid =
    Ctypes.(
      Int32.equal !@(from_voidp int32_t packets) 1l
      && Char.equal !@(bytes +@ 12) '\x01'
      && Char.equal !@(bytes +@ 13) '\x00'
      && Char.equal !@(bytes +@ 14) '\xF8')
  in
  if valid then Atomic.incr count else Atomic.set count (-100)

let delivery env log =
  let sleep = Eio.Time.sleep (Eio.Stdenv.clock env) in
  let wait_for status count =
    let matches line = String.is_substring line ~substring:status in
    wait_until sleep (fun () ->
      List.count (Stdio.In_channel.read_lines log) ~f:matches >= count)
  in
  let prefix = Printf.sprintf "MP-CI-%Ld" (B.timestamp ()) in
  let pulse = make_pulse () in
  let receive_count = Atomic.make 0 in
  let receive = count_clock receive_count in
  let cycle client n =
    let src = B.endpoint client (prefix ^ "-in") B.make_src in
    let dst =
      B.endpoint client (prefix ^ "-out") (fun c name ->
        B.make_dst c name receive Ctypes.null)
    in
    wait_for "[available]" n;
    if Atomic.get receive_count <> n - 1 then failwith "Late duplicate";
    pulse src;
    wait_until sleep (fun () -> Atomic.get receive_count <> n - 1);
    sleep 0.3;
    if Atomic.get receive_count <> n then failwith "Unexpected or duplicate Clock";
    List.iter [ src; dst ] ~f:(fun id -> B.check "MIDIEndpointDispose" (dispose id));
    wait_for "[both ports missing]" n;
    if
      List.mem (B.source_ids ()) src ~equal:Int.equal
      || List.mem (B.destination_ids ()) dst ~equal:Int.equal
    then failwith "Fixture still present"
  in
  Stdio.printf
    {|{"devices":{"a":"%s-in","b":"%s-out"},"routes":[{"from":"a","to":["b"]}]}
%!|}
    prefix
    prefix;
  Native.with_client "midipatch CI" None (fun client ->
    cycle client 1;
    cycle client 2);
  ignore (Stdlib.Sys.opaque_identity (Some receive))

(** Synthetic clocks from two unique virtual sources. The second stream
    simulates a return. It is not a measurement of relay performance. *)
let clocks env =
  let sleep = Eio.Time.sleep (Eio.Stdenv.clock env) in
  let prefix = Printf.sprintf "MP-Diag-%Ld" (B.timestamp ()) in
  let pulse = make_pulse () in
  Native.with_client "midipatch trace fixture" None (fun client ->
    let src = B.endpoint client (prefix ^ "-a") B.make_src in
    let dst = B.endpoint client (prefix ^ "-b") B.make_src in
    Stdio.printf
      {|{"devices":{"a":"%s-a","b":"%s-b"},"routes":[{"from":"a","to":["b"]}]}
%!|}
      prefix
      prefix;
    for i = 1 to 350 do
      pulse src;
      sleep (if i % 120 = 0 then 0.014 else 0.001);
      pulse dst;
      sleep 0.019
    done)

let execute mode cycles () =
  Eio_main.run (fun env ->
    match mode with
    | `Delivery -> delivery env (Stdlib.Sys.getenv "MP_TEST_LOG")
    | `Clocks -> clocks env
    | `Pair -> pair env
    | `Cancel -> cancel env
    | `Burst -> burst env
    | `Event -> measure env cycles false
    | `Poll -> measure env cycles true)

let term =
  let open Cmdliner in
  let open Term.Syntax in
  let+ cycles =
    Arg.(value & opt int 10 & info [ "cycles" ] ~doc:"Cycles per direction (1-100).")
  and+ mode =
    Arg.(
      value
      & vflag
          `Event
          [ `Delivery, info [ "delivery" ] ~doc:"Test reconnect against the CI router."
          ; ( `Clocks
            , info [ "clocks" ] ~doc:"Simulate two virtual Clock streams with outliers." )
          ; ( `Pair
            , info
                [ "pair" ]
                ~doc:"Print a temporary JSON plan and cycle its two virtual ports twice."
            )
          ; `Poll, info [ "poll" ] ~doc:"Use the 100 ms control loop."
          ; `Burst, info [ "burst" ] ~doc:"Coalesce eight virtual sources."
          ; `Cancel, info [ "cancel" ] ~doc:"Cancel an idle watcher."
          ])
  in
  if cycles < 1 || cycles > 100
  then `Error (true, "--cycles: 1–100")
  else `Ok (execute mode cycles)

let () =
  let open Cmdliner in
  let command = Cmd.v (Cmd.info "runloop-probe") (Term.ret term) in
  match Cmd.eval_value command with
  | Ok (`Ok run) -> run ()
  | Ok (`Help | `Version) -> ()
  | Error _ -> Stdlib.exit Cmd.Exit.cli_error
