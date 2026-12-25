open Base
open Patch_domain

type connection = Connection of int

type ports =
  { sources : (string * Endpoint.Source.t) list
  ; destinations : (string * Endpoint.Destination.t) list
  }

type t = Session.t

let with_client = Session.with_session

let ports (t : t) =
  let module B = (val t.api) in
  Or_error.try_with (fun () ->
    B.poll_changes ();
    { sources = List.map (B.sources ()) ~f:(fun (s, id) -> s, Endpoint.Source.of_int id)
    ; destinations =
        List.map (B.destinations ()) ~f:(fun (s, id) -> s, Endpoint.Destination.of_int id)
    })

let connect (t : t) (r : Route.t) =
  let module B = (val t.api) in
  Or_error.try_with (fun () ->
    Connection
      (B.connect
         (Endpoint.Source.to_int r.source)
         (Endpoint.Destination.to_int r.destination)))

let disconnect (t : t) (Connection id) =
  let module B = (val t.api) in
  Or_error.try_with (fun () -> B.disconnect id)

type monitor =
  { feeds : (int, Activity.t Atomic.t, Int.comparator_witness) Map.t Atomic.t
  ; attach : int -> unit
  ; detach : int -> unit
  ; failure : Error.t option Atomic.t
  }

let rec push feed bytes =
  let old = Atomic.get feed in
  if not (Atomic.compare_and_set feed old (Activity.add old bytes)) then push feed bytes

let receive feeds failure packets _ context =
  try
    let id = Stdlib.Nativeint.to_int (Ctypes.raw_address_of_ptr context) in
    Option.iter
      (Map.find (Atomic.get feeds) id)
      ~f:(fun feed -> Packet.iter packets ~f:(fun _ bytes -> push feed bytes))
  with
  | exn -> Atomic.set failure (Some (Error.of_exn exn))

let monitor (t : t) =
  let module B = (val t.api) in
  let open Ctypes in
  Or_error.try_with (fun () ->
    let feeds = Atomic.make (Map.empty (module Int))
    and failure = Atomic.make None in
    let callback = t.retain (receive feeds failure) in
    let port =
      B.endpoint t.client "midipatch monitor" (fun c n -> B.make_in c n callback null)
    in
    (* The refCon is an opaque endpoint tag, never dereferenced. *)
    let attach id =
      B.check
        "MIDIPortConnectSource"
        (B.attach port id (ptr_of_raw_address (Stdlib.Nativeint.of_int id)))
    in
    let detach id =
      if List.exists (B.sources ()) ~f:(fun (_, source) -> Int.equal id source)
      then B.check "MIDIPortDisconnectSource" (B.detach port id)
    in
    { feeds; attach; detach; failure })

let watch m routes =
  let wanted =
    List.filter_map routes ~f:(function
      | _, Route.Ready r -> Some (Endpoint.Source.to_int r.source)
      | _ -> None)
    |> Set.of_list (module Int)
  in
  let current = Set.of_list (module Int) (Map.keys (Atomic.get m.feeds)) in
  let apply ids f =
    Set.to_list ids |> List.map ~f:(fun id -> Or_error.try_with (fun () -> f id))
  in
  let removed =
    apply (Set.diff current wanted) (fun id ->
      Atomic.set m.feeds (Map.remove (Atomic.get m.feeds) id);
      m.detach id)
  in
  let added =
    apply (Set.diff wanted current) (fun id ->
      m.attach id;
      Atomic.set
        m.feeds
        (Map.set (Atomic.get m.feeds) ~key:id ~data:(Atomic.make Activity.empty)))
  in
  Or_error.combine_errors_unit (removed @ added)

let drain m =
  match Atomic.exchange m.failure None with
  | Some e -> Error e
  | None ->
    Ok
      (Map.to_alist (Atomic.get m.feeds)
       |> List.map ~f:(fun (id, a) -> id, Atomic.exchange a Activity.empty))
