open Base

let field screen y x value = Screen.put screen y x (Notty.I.string Notty.A.empty value)
let contains text substring = String.is_substring text ~substring
let expect label value = Alcotest.(check bool) label true value

let frame ?(width = 80) meter =
  let screen = Screen.create (width, 12) in
  field screen 3 2 "Launchpad";
  field screen 3 50 meter;
  field screen 5 1 "КОНСОЛЬ";
  field screen 6 1 "23:18:20  PC 017";
  screen

let stable () =
  let diff = Screen.diff (Some (frame "●")) (frame "●") in
  Alcotest.(check string) "silent" "" diff

let meters () =
  let diff = Screen.diff (Some (frame "·")) (frame "●") in
  expect "meter position" (contains diff "\027[4;51H");
  expect "new value" (contains diff "●");
  List.iter [ "\027[K"; "\027[2J"; "Launchpad"; "КОНСОЛЬ"; "PC 017" ] ~f:(fun s ->
    expect "no collateral repaint" (not (contains diff s)));
  expect "sync start" (String.is_prefix diff ~prefix:"\027[?2026h");
  expect "park cursor and finish" (String.is_suffix diff ~suffix:"\027[12;1H\027[?2026l")

let clear () =
  let before = frame "●"
  and after = frame "●" in
  field before 7 0 "漢字";
  let diff = Screen.diff (Some before) after in
  expect "removed row" (contains diff "\027[8;1H");
  expect "blank row" (contains diff (String.make 80 ' '));
  expect "history preserved" (not (contains diff "PC 017"))

let shrink () =
  let before = frame "●"
  and after = frame "●" in
  field before 11 0 ": reload";
  field after 11 0 ": r";
  let diff = Screen.diff (Some before) after in
  expect "new command" (contains diff ": r");
  expect "old suffix erased" (contains diff (String.make 77 ' '))

let resize () =
  let diff = Screen.diff (Some (frame "·")) (frame ~width:70 "·") in
  expect "invalidate" (contains diff "\027[2J");
  expect "restore console" (contains diff "PC 017")

(** Reproduce the recording's six active rows above a full PC log. *)
let dashboard () =
  let open Patch_domain in
  let open Dashboard_model in
  let state = create ~domains:4 in
  let edge i =
    let source = Endpoint.Source.of_int 1 in
    let destination = Endpoint.Destination.of_int (i + 10) in
    ( Plan.{ source = "Controller"; destination = Int.to_string i }
    , Route.Ready { source; destination } )
  in
  update_routes state (List.init 6 ~f:edge);
  state.log <- List.init 60 ~f:(fun _ -> "23:18:20", Midi_event, "PC 017");
  let next notes =
    sample state [ 1, { Activity.empty with notes; clocks = 7 } ];
    Dashboard_view.draw state (212, 62)
  in
  let before = next 0 in
  let diff = Screen.diff (Some before) (next 1) in
  expect "actual activity" (contains diff "▂");
  List.iter
    [ "Controller"; "23:18"; "PC 017"; "КОНСОЛЬ"; "midipatch"; "\027[K"; "\027[2J" ]
    ~f:(fun s -> expect "stable dashboard" (not (contains diff s)))

let () =
  let case s f = Alcotest.test_case s `Quick f in
  Alcotest.run
    "screen"
    [ ( "updates"
      , [ case "unchanged" stable
        ; case "meter only" meters
        ; case "clear line" clear
        ; case "shorter command" shrink
        ; case "resize" resize
        ; case "six routes over a full console" dashboard
        ] )
    ]
