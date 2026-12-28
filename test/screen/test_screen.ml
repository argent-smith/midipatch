open Base

let translated en ru =
  match Patch_domain.Locale.language with
  | En -> en
  | Ru -> ru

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

(** Meter updates leave the visible route console untouched. *)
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
  let initial = Screen.diff None before in
  expect "tree log" (contains initial "PC 017");
  expect "one input" (List.length (Dashboard_view.matrix state 212 62).inputs = 1);
  expect "six outputs" (List.length (Dashboard_view.matrix state 212 62).outputs = 6);
  let diff = Screen.diff (Some before) (next 1) in
  expect "actual activity" (contains diff "▂");
  List.iter
    [ "Controller"; "23:18"; "PC 017"; "КОНСОЛЬ"; "midipatch"; "\027[K"; "\027[2J" ]
    ~f:(fun s -> expect "stable dashboard" (not (contains diff s)))

let matrix_scroll () =
  let open Patch_domain in
  let open Dashboard_model in
  let t = create ~domains:4 in
  toggle_routes t;
  let edge source destination status = Plan.{ source; destination }, status in
  update_routes
    t
    [ edge "A" "X" Route.Missing_source
    ; edge "B" "Y" Route.Missing_destination
    ; edge "C" "Z" Route.Missing_both
    ];
  let render () = Screen.diff None (Dashboard_view.draw t (56, 9)) in
  let first = render () in
  List.iter
    [ translated "no input" "нет входа"; translated "no output" "нет выхода" ]
    ~f:(fun s -> expect s (contains first s));
  expect "outside viewport" (not (contains first (translated "both missing" "нет обоих")));
  t.lane <- 1;
  t.offset <- 1;
  expect "last crossing" (contains (render ()) (translated "both missing" "нет обоих"));
  log t Warning "matrix warning";
  let large = Screen.diff None (Dashboard_view.draw t (120, 25)) in
  expect "matrix log" (contains large "matrix warning");
  expect "hidden log" (not (contains (render ()) "matrix warning"));
  select t Console;
  expect "retained log" (contains (render ()) "matrix warning")

let spacing () =
  let legend, top, gap, pad = Dashboard_view.tree_spacing 20 4 in
  expect "separated groups" (legend = 2 && top = 6 && gap = 2 && pad = 1);
  for h = 9 to 64 do
    for last = 0 to h - 9 do
      let legend, top, gap, pad = Dashboard_view.tree_spacing h last in
      expect "heading below legend" (top - 1 - pad > legend);
      expect "room for meters and footer" (top + (last * gap) + 3 < h - 1)
    done
  done

let topology () =
  let open Patch_domain in
  let open Dashboard_model in
  let t = create ~domains:4 in
  let edge source destination = Plan.{ source; destination }, Route.Missing_both in
  update_routes
    t
    [ edge "Pads" "Hub"; edge "Hub" "Keys"; edge "Hub" "FX"; edge "Hub" "Rack" ];
  let render () = Screen.diff None (Dashboard_view.draw t (120, 24)) in
  let open Dashboard_theme in
  expect "input role" (phys_equal (role t.routes "Pads") Input);
  expect "hub role" (phys_equal (role t.routes "Hub") Hub);
  expect "receiver role" (phys_equal (role t.routes "Keys") Receiver);
  let tree = render () in
  List.iter
    [ "Pads"
    ; "Hub"
    ; "Keys"
    ; "Rack"
    ; "─┼"
    ; translated "HUB" "УЗЕЛ"
    ; translated "FLOW / 1s" "ПОТОК / 1с"
    ]
    ~f:(fun s -> expect s (contains tree s));
  let compact = Screen.diff None (Dashboard_view.draw t (56, 9)) in
  expect "compact meter block" (contains compact (translated "ACTIVITY" "АКТИВНОСТЬ"));
  expect "inline meters" (not (contains tree (translated "ACTIVITY" "АКТИВНОСТЬ")));
  toggle_routes t;
  expect "matrix" (contains (render ()) (translated "DESTINATION" "ПОЛУЧАТЕЛЬ"));
  toggle_routes t;
  update_routes t [ edge "A" "B"; edge "B" "A" ];
  expect "cycle" (List.length (Dashboard_view.branches t) = 2)

let views () =
  let open Patch_domain in
  let open Dashboard_model in
  let t = create ~domains:4 in
  let send bytes = sample t [ 1, Activity.add Activity.empty bytes ] in
  let render size = Screen.diff None (Dashboard_view.draw t size) in
  let shows s = expect s (contains (render (120, 28)) s) in
  send "\x92\x3c\x64\xb2\x4a\x7f\xc2\x1c";
  select t Pattern;
  List.iter [ "C-4"; "100"; "074"; "127"; "028" ] ~f:shows;
  freeze t;
  send "\xc2\x1d";
  select t Timeline;
  shows (translated "HOLD" "ПАУЗА");
  shows "P1C";
  freeze t;
  shows "P1D";
  t.back <- 1;
  select t Pattern;
  shows (translated "ROW 000" "ШАГ 000");
  List.iter [ Routes; Pattern; Timeline; Console ] ~f:(fun view ->
    select t view;
    List.iter [ 55; 56; 77; 78; 89; 90; 212 ] ~f:(fun width ->
      ignore (render (width, 9) : string)))

let grouped_header () =
  let open Patch_domain in
  let open Dashboard_model in
  let t = create ~domains:4 in
  let edge id name =
    let source = Endpoint.Source.of_int id in
    let destination = Endpoint.Destination.of_int 10 in
    Plan.{ source = name; destination = "Out" }, Route.Ready { source; destination }
  in
  let a = "Launchpad Pro MK3 LPProMK3 MIDI"
  and b = "Midihub MH-2WBCRJQ AG Midihub A" in
  update_routes t [ edge 1 a; edge 2 b ];
  t.log <- [];
  let notes = Activity.add Activity.empty "\x92\x3c\x64\x97\x3c\x64\x9d\x3c\x64" in
  sample t [ 1, notes; 2, notes ];
  select t Pattern;
  let render width = Screen.diff None (Dashboard_view.draw t (width, 9)) in
  let full = render 146 in
  List.iter [ a; b; "CH 03"; "CH 08"; "CH 14"; "C-4" ] ~f:(fun s ->
    expect s (contains full s));
  t.lane <- 1;
  expect "partial source group" (contains (render 56) a);
  select t Timeline;
  let wide = Screen.diff None (Dashboard_view.draw t (212, 30)) in
  List.iter [ a; b; "CH 03"; "CH 14"; "C-4" ] ~f:(fun s -> expect s (contains wide s));
  t.lane <- 0;
  expect "no orphan title" (not (contains (render 56) b));
  t.lane <- 1;
  let scrolled = render 56 in
  List.iter [ a; b; "CH 14" ] ~f:(fun s -> expect s (contains scrolled s))

let () =
  let case s f = Alcotest.test_case s `Quick f in
  Alcotest.run
    "screen"
    [ ( "updates"
      , [ case "adaptive spacing" spacing
        ; case "tree topology" topology
        ; case "matrix scrolling" matrix_scroll
        ; case "grouped header" grouped_header
        ; case "shared history" views
        ; case "unchanged" stable
        ; case "meter only" meters
        ; case "clear line" clear
        ; case "shorter command" shrink
        ; case "resize" resize
        ; case "six routes in a matrix" dashboard
        ] )
    ]
