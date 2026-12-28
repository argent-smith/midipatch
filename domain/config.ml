(** Translate the JSON schema into a validated graph without consulting the operating
    system. *)

open Base
open Or_error.Monad_infix

(* Keep the devices object as JSON until its keys have been checked for duplicates. A
   map decoder could silently discard one binding. *)
module Raw = struct
  open Ppx_yojson_conv_lib.Yojson_conv.Primitives

  type route =
    { from : string
    ; targets : string list [@key "to"]
    }
  [@@deriving of_yojson]

  type devices = Yojson.Safe.t

  let devices_of_yojson json = json

  type t =
    { devices : devices
    ; routes : route list
    }
  [@@deriving of_yojson]
end

(* Whitespace-only aliases and names are invalid. Keep the original spelling of valid
   names for exact endpoint matching. *)
let decode_devices = function
  | `Assoc pairs ->
    List.map pairs ~f:(function
      | key, `String name
        when (not (String.is_empty (String.strip name)))
             && not (String.is_empty (String.strip key)) -> Ok (key, name)
      | key, _ -> Or_error.error_string (Locale.(render invalid_port) ~key ()))
    |> Or_error.combine_errors
    >>= fun pairs ->
    (match Map.of_alist (module String) pairs with
     | `Ok devices -> Ok devices
     | `Duplicate_key key ->
       Or_error.error_string (Locale.(render duplicate_device) ~key ()))
  | _ -> Or_error.error_string Locale.(get devices_object)

let decode json =
  try Ok (Raw.t_of_yojson json) with
  | Ppx_yojson_conv_lib.Yojson_conv.Of_yojson_error (reason, _) ->
    let detail =
      match reason with
      | Failure msg -> msg
      | exn -> Exn.to_string exn
    in
    Or_error.error_string (Locale.(render schema_error) ~detail ())

(* Both ends of each edge can fail independently. Collect lookup errors across the
   entire fan-out before checking the graph for cycles. *)
let parse json =
  decode json
  >>= fun config ->
  decode_devices config.devices
  >>= fun devices ->
  let find key =
    Or_error.of_option
      (Map.find devices key)
      ~error:(Error.of_string (Locale.(render unknown_port) ~key ()))
  in
  List.map config.routes ~f:(fun (r : Raw.route) ->
    let destinations =
      if List.is_empty r.targets
      then Or_error.error_string (Locale.(render no_targets) ~name:r.from ())
      else List.map r.targets ~f:find |> Or_error.combine_errors
    in
    Or_error.map2 (find r.from) destinations ~f:(fun source ->
      List.map ~f:(fun destination -> { Plan.source; destination })))
  |> Or_error.combine_errors
  >>= fun groups -> Plan.create (List.concat groups)
