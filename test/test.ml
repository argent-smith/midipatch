open Base
open Midipatch
open Patch_domain
open Endpoint

let parse s = Yojson.Safe.from_string s |> Config.parse

let good =
  {|{"devices":{"lp":"LP","hub":"Hub","a":"A","b":"B"},
"routes":[{"from":"lp","to":["hub"]},{"from":"hub","to":["a","b"]}]}|}

let original = Or_error.ok_exn (parse good)
let edges = Plan.edges original

let invalid routes =
  let json =
    Printf.sprintf {|{"devices":{"a":"A","b":"B","c":"A"},"routes":%s}|} routes
  in
  Alcotest.(check bool) "отказ" true (Result.is_error (parse json))

let plan pairs =
  List.map pairs ~f:(fun (source, destination) -> { Plan.source; destination })
  |> Plan.create
  |> Or_error.ok_exn

let ab = plan [ "A", "B" ]
let src = Source.of_int
let dst = Destination.of_int

let resolve p sources destinations =
  Plan.resolve
    p
    ~sources:(List.map sources ~f:(fun (n, i) -> n, src i))
    ~destinations:(List.map destinations ~f:(fun (n, i) -> n, dst i))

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

let snapshot plan =
  resolve
    plan
    [ "A", 1; "B", 2 ]
    [ "A", 1; "B", 2; "C", 3; "D", 4; "E", 5; "X", 6; "X", 7 ]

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
  let wait () =
    Lwt.return (Option.value (Queue.dequeue remaining) ~default:Router.Stop)
  in
  let result =
    Lwt_main.run
      (Router.serve
         ~snapshot:read
         ~commands:{ connect; disconnect }
         ~initial
         ~wait
         ~report:ignore
         ~warn:(fun _ -> Int.incr warnings))
  in
  Result.is_ok result, List.rev !log, !warnings

let expect expected actual =
  Alcotest.(check (triple bool (list int) int)) "состояние" expected actual

let reload p = Router.Reload (Ok (plan p))

let lifecycle () =
  let steps = ref [ Some 2; Some 2; None; Some 3 ] in
  let read p =
    let head = List.hd_exn !steps in
    steps := List.tl_exn !steps;
    resolve p [ "A", 1 ] (Option.value_map head ~default:[] ~f:(fun i -> [ "B", i ]))
  in
  expect (true, [ 2; -2; 3; -3 ], 0) (execute ~read [ Tick; Tick; Tick ])

let rollback () =
  expect
    (false, [ 2; 3; -2 ], 0)
    (execute ~initial:(plan [ "A", "B"; "A", "C" ]) ~fail_connect:3 [])

let cancellation () =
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
  let p =
    Router.serve
      ~snapshot
      ~commands
      ~initial:ab
      ~wait:(fun () -> fst (Lwt.task ()))
      ~report:ignore
      ~warn:ignore
  in
  Lwt.cancel p;
  Alcotest.(check (list int)) "отмена" [ 2 ] !closed

let stats () =
  let s = Statistics.summarize [ 4.; 1.; 3.; 2. ] |> Or_error.ok_exn in
  Alcotest.(check (float 0.001)) "p50" 2.5 s.p50;
  Alcotest.(check (float 0.001)) "p95" 4. s.p95;
  Alcotest.(check bool) "нет данных" true (Result.is_error (Statistics.summarize []))

let expect_errors result fragments =
  let error =
    Result.error result
    |> Option.value_or_thunk ~default:(fun () -> Alcotest.fail "Expected an error")
  in
  let message = Error.to_string_hum error in
  List.iter fragments ~f:(fun substring ->
    Alcotest.(check bool) message true (String.is_substring message ~substring))

let () =
  let test name f = Alcotest.test_case name `Quick f in
  let reject name json = test name (fun () -> invalid json) in
  Alcotest.run
    "midipatch"
    [ ( "plan"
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
        ; test "cleanup" rollback
        ; test "snapshot failure issues no commands" (fun () ->
            expect (false, [], 0) (execute ~read:(fun _ -> failwith "snapshot") []))
        ; test "snapshot failure keeps active routes" (fun () ->
            let calls = ref 0 in
            let read p =
              Int.incr calls;
              if !calls = 2 then Or_error.error_string "snapshot" else snapshot p
            in
            expect (true, [ 2; -2 ], 1) (execute ~read [ reload [ "A", "C" ]; Tick ]))
        ; test "missing sides" missing
        ; test "cancel" cancellation
        ; test "add before remove" (fun () ->
            expect (true, [ 2; 3; -2; -3 ], 0) (execute [ reload [ "A", "C" ] ]))
        ; test "partial reload" (fun () ->
            expect
              (true, [ 2; 3; 4; -3; -2 ], 1)
              (execute ~fail_connect:4 [ reload [ "A", "C"; "A", "D" ]; Tick ]))
        ; test "ambiguous reload" (fun () ->
            expect (true, [ 2; -2 ], 1) (execute [ reload [ "A", "X" ]; Tick ]))
        ; test "invalid reload" (fun () ->
            expect
              (true, [ 2; -2 ], 1)
              (execute [ Reload (Or_error.error_string "ошибка"); Tick ]))
        ; test "transient cycle" (fun () ->
            expect (true, [ 2; -2 ], 1) (execute [ reload [ "B", "A" ]; Tick ]))
        ; test "disconnect failure" (fun () ->
            expect
              (false, [ 2; 3; -2; -3; -2 ], 1)
              (execute ~initial:(plan [ "A", "B"; "A", "C" ]) ~fail_close:2 []))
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
