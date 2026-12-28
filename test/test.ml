(** Hardware-independent regression suite. Synthetic endpoint snapshots and scripted
    backend operations exercise the same reconciliation loop as the CLI. *)

open Base
open Midipatch
open Patch_domain
open Endpoint

(** Decode a JSON fixture using the production configuration parser. *)
let parse s = Yojson.Safe.from_string s |> Config.parse

(** A controller feeds one hub which fans out to two devices. The hub appears in both
   endpoint directions. *)
let good =
  {|{"devices":{"lp":"LP","hub":"Hub","a":"A","b":"B"},
"routes":[{"from":"lp","to":["hub"]},{"from":"hub","to":["a","b"]}]}|}

(** The validated fan-out fixture used for resolution tests. *)
let original = Or_error.ok_exn (parse good)

(** The expected traversal order for the fan-out fixture. *)
let edges = Plan.edges original

(** Alias different keys to the same display name to exercise validation after
   expansion. *)
let invalid routes =
  let json =
    Printf.sprintf {|{"devices":{"a":"A","b":"B","c":"A"},"routes":%s}|} routes
  in
  Alcotest.(check bool) "отказ" true (Result.is_error (parse json))

(** Create a validated plan from pairs of display names. *)
let plan pairs =
  List.map pairs ~f:(fun (source, destination) -> { Plan.source; destination })
  |> Plan.create
  |> Or_error.ok_exn

(** The smallest live graph used by the router scripts. *)
let ab = plan [ "A", "B" ]

(** Wrap a synthetic input reference. *)
let src = Source.of_int

(** Wrap a synthetic output reference. *)
let dst = Destination.of_int

(** Resolve a fixture with independently typed source and destination IDs. *)
let resolve p sources destinations =
  Plan.resolve
    p
    ~sources:(List.map sources ~f:(fun (n, i) -> n, src i))
    ~destinations:(List.map destinations ~f:(fun (n, i) -> n, dst i))

(** Check direction and ordering when a single fan-out target is missing. *)
let ports () =
  let routes =
    resolve original [ "LP", 1; "Hub", 2 ] [ "Hub", 3; "B", 4 ] |> Or_error.ok_exn
  in
  let ready s d = Route.Ready { source = src s; destination = dst d } in
  Alcotest.(check bool)
    "направления"
    true
    (List.equal
       Route.equal_availability
       (List.map routes ~f:snd)
       [ ready 1 3; Missing_destination; ready 2 4 ])

(** Test all three incomplete endpoint combinations. *)
let missing () =
  List.iter
    [ [], [], Route.Missing_both
    ; [], [ "B", 2 ], Missing_source
    ; [ "A", 1 ], [], Missing_destination
    ]
    ~f:(fun (sources, dest, expected) ->
      let actual = resolve ab sources dest |> Or_error.ok_exn in
      Alcotest.(check bool)
        "причина"
        true
        (List.equal Route.equal_availability [ expected ] (List.map actual ~f:snd)))

(** Use a deterministic topology with an intentionally ambiguous destination named X. *)
let snapshot plan =
  resolve
    plan
    [ "A", 1; "B", 2 ]
    [ "A", 1; "B", 2; "C", 3; "D", 4; "E", 5; "X", 6; "X", 7 ]

(** Consume scripted events and stop when the queue is empty. Positive numbers record
   connection attempts and negative numbers record releases, including failures.
   Return success, ordered operations and warning count. *)
let execute
      ?(initial = ab)
      ?(read = snapshot)
      ?(fail_connect = 0)
      ?(fail_close = 0)
      events
  =
  let remaining = Queue.of_list events
  and log = ref []
  and warnings = ref 0 in
  let record n = log := n :: !log in
  let connect (r : Route.t) =
    let n = Destination.to_int r.destination in
    record n;
    if n = fail_connect then Or_error.error_string "ошибка подключения" else Ok n
  in
  let disconnect n =
    record (-n);
    if n = fail_close then failwith "ошибка закрытия" else Ok ()
  in
  let wait () = Option.value (Queue.dequeue remaining) ~default:Router.Stop in
  let result =
    Router.serve
      ~snapshot:read
      ~commands:{ connect; disconnect }
      ~initial
      ~wait
      ~report:ignore
      ~warn:(fun _ -> Int.incr warnings)
  in
  Result.is_ok result, List.rev !log, !warnings

(** Compare success, connection history and number of recoverable errors. *)
let expect expected actual =
  Alcotest.(check (triple bool (list int) int)) "состояние" expected actual

(** Build a valid reload event from an ordered list of pairs. *)
let reload p = Router.Reload (Ok (plan p))

(** Simulate an unchanged scan, disappearance and reconnection under a new reference
   but the same display name. *)
let lifecycle () =
  let steps = ref [ Some 2; Some 2; None; Some 3 ] in
  let read p =
    let head = List.hd_exn !steps in
    steps := List.tl_exn !steps;
    resolve p [ "A", 1 ] (Option.value_map head ~default:[] ~f:(fun i -> [ "B", i ]))
  in
  expect (true, [ 2; -2; 3; -3 ], 0) (execute ~read [ Changed; Changed; Changed ])

(** Fail the second acquisition to check that the first successful handle is released. *)
let rollback () =
  expect
    (false, [ 2; 3; -2 ], 0)
    (execute ~initial:(plan [ "A", "B"; "A", "C" ]) ~fail_connect:3 [])

(** Drive the router through a supplied exit path and verify that the sole acquired
   handle is released exactly once. *)
let check_cleanup run =
  let closed = ref [] in
  let commands =
    Router.
      { connect = (fun _ -> Ok 2)
      ; disconnect =
          (fun id ->
            closed := id :: !closed;
            Ok ())
      }
  in
  let serve wait =
    Router.serve ~snapshot ~commands ~initial:ab ~wait ~report:ignore ~warn:ignore
  in
  run serve;
  Alcotest.(check (list int)) "cleanup once" [ 2 ] !closed

(** Race a blocked event wait against completion on a managed domain. Cancellation
   must unwind the resource log. *)
let cancellation () =
  check_cleanup (fun serve ->
    Eio_main.run (fun env ->
      Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
        let route () = serve Eio.Fiber.await_cancel in
        Eio.Fiber.first route (fun () -> Ok ())))
    |> Or_error.ok_exn)

(** A raising event source must preserve its exception after releasing resources. *)
let failed_wait () =
  check_cleanup (fun serve ->
    Alcotest.check_raises "wait failure" Stdlib.Exit (fun () ->
      ignore (serve (fun () -> raise Stdlib.Exit))))

(** Check the even median, upper rank and rejection of empty samples. *)
let stats () =
  let s = Statistics.summarize [ 4.; 1.; 3.; 2. ] |> Or_error.ok_exn in
  Alcotest.(check (float 0.001)) "p50" 2.5 s.p50;
  Alcotest.(check (float 0.001)) "p95" 4. s.p95;
  Alcotest.(check bool) "нет данных" true (Result.is_error (Statistics.summarize []))

(** Check each independent diagnostic without depending on the exact formatting of the
   combined error. *)
let expect_errors result fragments =
  let error =
    Result.error result
    |> Option.value_or_thunk ~default:(fun () -> Alcotest.fail "Expected an error")
  in
  let message = Error.to_string_hum error in
  List.iter fragments ~f:(fun substring ->
    Alcotest.(check bool) message true (String.is_substring message ~substring))

let tracker_clock () =
  let tick t i =
    let a = Activity.add ~at:(Float.of_int i *. 20.) Activity.empty "\xf8" in
    Tracker.sample t ~sources:[ 1; 2 ] [ 2, a; 1, a ]
  in
  let t = List.fold (List.init 25 ~f:Fn.id) ~init:Tracker.empty ~f:tick in
  Alcotest.(check (option int)) "master" (Some 1) t.master;
  Alcotest.(check int) "one clock" 25 t.pulses;
  Alcotest.(check int) "six pulses per step" 4 t.step;
  Alcotest.(check (option (float 0.01))) "BPM" (Some 125.) (Tracker.bpm t);
  let start = Activity.add Activity.empty "\xfa" in
  let reset = Tracker.sample t ~sources:[ 1; 2 ] [ 1, start ] in
  Alcotest.(check int) "restart" 0 reset.step

let tracker_events () =
  let frame = Activity.add Activity.empty "\x92\x3c\xf8\x64\x3d\x00\xb2\x4a\x7f" in
  let t = Tracker.sample Tracker.empty ~sources:[ 1; 2 ] [ 1, frame; 2, frame ] in
  Alcotest.(check int) "distinct inputs" 2 (List.length (Tracker.lanes t));
  let cell = Tracker.cell (List.hd_exn t.rows) (1, 3) in
  Alcotest.(check (option (pair int int))) "running status off" (Some (61, 0)) cell.note;
  Alcotest.(check (option (pair int int))) "control" (Some (74, 127)) cell.control;
  let burst = Activity.add Activity.empty (String.make 500 '\xf8') in
  Alcotest.(check int) "bounded" 256 (List.length burst.trace);
  Alcotest.(check int) "full meter" 500 burst.clocks;
  let batch t _ = Tracker.sample t ~sources:[ 1 ] [ 1, burst ] in
  let history = List.fold (List.init 24 ~f:Fn.id) ~init:t ~f:batch in
  Alcotest.(check int) "history" 1024 (List.length history.rows);
  Alcotest.(check int) "first step evicted" 0 (List.length (Tracker.lanes history));
  Alcotest.(check bool) "overflow" true history.overflow

let locale_selection () =
  let check expected env =
    let language = Locale.detect (List.Assoc.find env ~equal:String.equal) in
    Alcotest.(check string) "language" expected (Messages.string_of_language language)
  in
  check "en" [];
  check "en" [ "LANG", "de_DE.UTF-8" ];
  check "ru" [ "LANG", "ru_RU.UTF-8" ];
  check "ru" [ "LANG", "C"; "LC_MESSAGES", "RU-ru" ];
  check "en" [ "LC_ALL", "C"; "LC_MESSAGES", "ru" ];
  check "ru" [ "MIDIPATCH_LANG", "ru"; "LC_ALL", "en" ];
  check "ru" [ "MIDIPATCH_LANG", ""; "LC_MESSAGES", "ru" ]

let translated_formats () =
  let count lang = Messages.Tr.route_count ~lang () ~count:6 () in
  Alcotest.(check string) "en" "Routes: 6" (count En);
  Alcotest.(check string) "ru" "Маршрутов: 6" (count Ru);
  let page lang = Messages.Tr.routing_page ~lang () ~page:2 ~total:4 () in
  Alcotest.(check string) "en page" "ROUTING   2/4" (page En);
  Alcotest.(check string) "ru page" "КОММУТАЦИЯ   2/4" (page Ru)

let () =
  let test name f = Alcotest.test_case name `Quick f in
  let reject name json = test name (fun () -> invalid json) in
  Alcotest.run
    "midipatch"
    [ "locale", [ test "precedence" locale_selection; test "formats" translated_formats ]
    ; ( "plan"
      , [ test "fanout" ports
        ; test "required fields" (fun () ->
            expect_errors (parse "{}") [ "devices"; "routes" ])
        ; test "all unknown ports" (fun () ->
            expect_errors
              (parse {|{"devices":{},"routes":[{"from":"src","to":["dst1","dst2"]}]}|})
              [ "src"; "dst1"; "dst2" ])
        ; test "both ambiguous ports" (fun () ->
            expect_errors (resolve ab [ "A", 1; "A", 2 ] [ "B", 3; "B", 4 ]) [ "A"; "B" ])
        ; test "duplicate device" (fun () ->
            Alcotest.(check bool)
              "Повтор ключа"
              true
              (Result.is_error
                 (parse
                    {|{"devices":{"a":"A","a":"X","b":"B"},"routes":[{"from":"a","to":["b"]}]}|})))
        ; test "order" (fun () ->
            Alcotest.(check (list (pair string string)))
              "порядок"
              [ "LP", "Hub"; "Hub", "A"; "Hub", "B" ]
              (List.map edges ~f:(fun (e : Plan.edge) -> e.source, e.destination)))
        ; reject "no routes" "[]"
        ; reject "cycle" {|[{"from":"a","to":["b"]},{"from":"b","to":["a"]}]|}
        ; reject "alias loop" {|[{"from":"a","to":["c"]}]|}
        ; reject "duplicate" {|[{"from":"a","to":["b","b"]}]|}
        ; reject "missing" {|[{"from":"a","to":["z"]}]|}
        ; reject "empty" {|[{"from":"a","to":[]}]|}
        ; reject "typo" {|[{"from":"a","to":["b"],"too":[]}]|}
        ; test "ambiguous" (fun () ->
            Alcotest.(check bool)
              "дубли"
              true
              (Result.is_error (Endpoint.find (Endpoint.index [ "A", 1; "A", 2 ]) "A")))
        ] )
    ; ( "runtime"
      , [ test "hotplug" lifecycle
        ; test "idle does not enumerate ports" (fun () ->
            let reads = ref 0 in
            let read p =
              Int.incr reads;
              snapshot p
            in
            expect
              (true, [ 2; -2 ], 0)
              (execute ~read [ Idle; Idle; Changed; Idle; Idle ]);
            Alcotest.(check int) "initial and changed" 2 !reads)
        ; test "retry failed snapshot without a new notification" (fun () ->
            let reads = ref 0 in
            let read p =
              Int.incr reads;
              if !reads = 2 then Or_error.error_string "offline" else snapshot p
            in
            expect (true, [ 2; -2 ], 1) (execute ~read [ Changed; Idle; Idle ]);
            Alcotest.(check int) "one retry" 3 !reads)
        ; test "cleanup" rollback
        ; test "snapshot failure issues no commands" (fun () ->
            expect (false, [], 0) (execute ~read:(fun _ -> failwith "snapshot") []))
        ; test "snapshot failure keeps active routes" (fun () ->
            let calls = ref 0 in
            let read p =
              Int.incr calls;
              if !calls = 2 then Or_error.error_string "snapshot" else snapshot p
            in
            expect (true, [ 2; -2 ], 1) (execute ~read [ reload [ "A", "C" ]; Changed ]))
        ; test "missing sides" missing
        ; test "cancel" cancellation
        ; test "exception cleanup" failed_wait
        ; test "add before remove" (fun () ->
            expect (true, [ 2; 3; -2; -3 ], 0) (execute [ reload [ "A", "C" ] ]))
        ; test "partial reload" (fun () ->
            expect
              (true, [ 2; 3; 4; -3; -2 ], 1)
              (execute ~fail_connect:4 [ reload [ "A", "C"; "A", "D" ]; Changed ]))
        ; test "ambiguous reload" (fun () ->
            expect (true, [ 2; -2 ], 1) (execute [ reload [ "A", "X" ]; Changed ]))
        ; test "invalid reload" (fun () ->
            expect
              (true, [ 2; -2 ], 1)
              (execute [ Reload (Or_error.error_string "ошибка"); Changed ]))
        ; test "transient cycle" (fun () ->
            expect (true, [ 2; -2 ], 1) (execute [ reload [ "B", "A" ]; Changed ]))
        ; test "disconnect failure" (fun () ->
            expect
              (false, [ 2; 3; -2; -3; -2 ], 1)
              (execute ~initial:(plan [ "A", "B"; "A", "C" ]) ~fail_close:2 []))
        ] )
    ; ( "stress"
      , [ test "packed MIDI and interleaved clock" (fun () ->
            let packets =
              Stress.decode ~at:42. "\xBFw\xF8\x00w\x01\xCF\x10\xC7\x00\xF8"
            in
            Alcotest.(check int) "clocks" 2 (List.length (Stress.clocks packets));
            Alcotest.(check int)
              "scene"
              1
              (List.length (Stress.programs ~channel:16 packets));
            Alcotest.(check int)
              "reply"
              1
              (List.length (Stress.programs ~channel:8 packets));
            Stress.check_controls ~sent:2 packets |> Or_error.ok_exn)
        ; test "CC wraps at 128" (fun () ->
            Alcotest.(check string) "channel and number" "\xBFw\x7F" (Stress.message 127);
            Alcotest.(check string) "wrap" "\xBFw\x00" (Stress.message 128);
            let samples =
              List.init 300 ~f:(fun i -> Stress.decode ~at:0. (Stress.message i))
              |> List.concat
            in
            Stress.check_controls ~sent:300 samples |> Or_error.ok_exn;
            Alcotest.(check bool)
              "missing"
              true
              (Result.is_error (Stress.check_controls ~sent:301 samples));
            Alcotest.(check bool)
              "reordered"
              true
              (Result.is_error (Stress.check_controls ~sent:300 (List.rev samples))))
        ; test "packet filters" (fun () ->
            let samples = Stress.decode ~at:0. "\xB0w\x01\xBFv\x01\xBFw" in
            Alcotest.(check bool) "ignored" true (List.is_empty samples))
        ; test "paired latency and added jitter" (fun () ->
            let r =
              Stress.analyze
                ~start:0.
                ~stop:60.
                [ -20.; 0.; 20.; 40.; 60. ]
                [ -19.; 1.; 22.; 41.; 61. ]
              |> Or_error.ok_exn
            in
            Alcotest.(check int) "window" 3 r.pulses;
            Alcotest.(check (float 0.001)) "tempo" 125. r.bpm;
            Alcotest.(check (float 0.001)) "latency" 2. r.latency.p99;
            Alcotest.(check (float 0.001)) "jitter" 1. r.jitter.p95)
        ; test "reject missing and ambiguous clocks" (fun () ->
            List.iter
              [ []; [ 1. ]; [ 1.; 1. ]; [ 1.; 21.; 22. ]; [ -1.; 21. ]; [ 1.; 31. ] ]
              ~f:(fun output ->
                Alcotest.(check bool)
                  "reject"
                  true
                  (Result.is_error
                     (Stress.analyze ~start:0. ~stop:40. [ 0.; 20. ] output))))
        ; test "retain tentative latency and jitter" (fun () ->
            let observe = Stress.observe ~start:0. ~stop:60. [ 0.; 20.; 40. ] in
            let w = observe [ 1.; 30.; 41. ] |> Or_error.ok_exn in
            Alcotest.(check int) "ambiguous" 1 w.ambiguous;
            Alcotest.(check (float 0.001)) "max" 10. w.stats.latency.maximum;
            Alcotest.(check (float 0.001)) "jitter" 9. w.stats.jitter.maximum;
            expect_errors w.validation [ "#2" ];
            List.iter
              [ [ 1.; 41. ]; [ 1.; 1.; 41. ] ]
              ~f:(fun xs ->
                Alcotest.(check bool) "unpairable" true (Result.is_error (observe xs))))
        ; test "identify ambiguous clock samples" (fun () ->
            let analyze = Stress.analyze ~start:0. ~stop:60. in
            let input = [ 0.; 20.; 40. ] in
            expect_errors
              (analyze input [ 1.; 1.; 41. ])
              [ Locale.(get clock_return) ^ " #2" ];
            expect_errors
              (analyze [ 0.; 0.; 40. ] [ 1.; 21.; 41. ])
              [ Locale.(get clock_input) ^ " #2" ];
            expect_errors (analyze input [ 1.; 30.; 41. ]) [ "#2"; "10.0000" ];
            expect_errors (analyze input [ -1.; 21.; 41. ]) [ "#1"; "-1.0000" ])
        ; test "scene replies" (fun () ->
            let r = Stress.responses [ 1.; 10. ] [ 2.; 12. ] |> Or_error.ok_exn in
            Alcotest.(check (float 0.001)) "median" 1.5 r.p50;
            List.iter
              [ [ 0.; 12. ]; [ 2. ] ]
              ~f:(fun replies ->
                Alcotest.(check bool)
                  "invalid PC"
                  true
                  (Result.is_error (Stress.responses [ 1.; 10. ] replies))))
        ; test "route independent of file order" (fun () ->
            let edge =
              Stress.route (plan [ "Hub", "A"; "LP", "Hub"; "Hub", "B" ])
              |> Or_error.ok_exn
            in
            Alcotest.(check string) "target" "Hub" edge.destination;
            Alcotest.(check bool)
              "ambiguous"
              true
              (Result.is_error (Stress.route (plan [ "A", "B"; "A", "C" ]))))
        ; test "bounded parameters" (fun () ->
            Stress.validate ~baseline:12 ~duration:60 ~rate:500 |> Or_error.ok_exn;
            expect_errors
              (Stress.validate ~baseline:0 ~duration:301 ~rate:1001)
              [ "baseline"; "duration"; "rate" ])
        ] )
    ; ( "activity"
      , [ test "tracker master" tracker_clock
        ; test "tracker events" tracker_events
        ; test "interleaved clock and running status" (fun () ->
            let bytes =
              List.map
                [ 0x90
                ; 60
                ; 0xf8
                ; 120
                ; 61
                ; 0
                ; 0x80
                ; 60
                ; 0
                ; 0xb3
                ; 1
                ; 2
                ; 3
                ; 4
                ; 0xcf
                ; 16
                ; 0xfc
                ]
                ~f:Char.of_int_exn
              |> String.of_char_list
            in
            let a = Activity.add Activity.empty bytes in
            Alcotest.(check (list int))
              "counts"
              [ 3; 2; 1; 1 ]
              [ a.notes; a.controls; a.programs; a.clocks ];
            Alcotest.(check bool)
              "newest first"
              true
              (match a.recent with
               | [ Stop; Program (16, 16) ] -> true
               | _ -> false))
        ; test "bounded event log" (fun () ->
            let a =
              Activity.add Activity.empty (String.make 1000 (Char.of_int_exn 0xfa))
            in
            Alcotest.(check int) "limit" 16 (List.length a.recent))
        ; test "ignore SysEx payload and incomplete note" (fun () ->
            let data =
              String.of_char_list
                (List.map [ 0x90; 1; 0xf0; 2; 3; 0xf8; 0xf7 ] ~f:Char.of_int_exn)
            in
            let a = Activity.add Activity.empty data in
            Alcotest.(check (pair int int)) "counts" (0, 1) (a.notes, a.clocks))
        ] )
    ; ( "diagnostics"
      , [ test "percentiles" stats
        ; test "unique probes" (fun () ->
            Alcotest.(check bool)
              "маркеры"
              false
              (List.contains_dup ~compare:String.compare (List.init 501 ~f:Probe.message)))
        ] )
    ]
