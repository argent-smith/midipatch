open Base
open Or_error.Monad_infix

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

let decode_devices = function
  | `Assoc pairs ->
    List.map pairs ~f:(function
      | key, `String name
        when (not (String.is_empty (String.strip name)))
             && not (String.is_empty (String.strip key)) -> Ok (key, name)
      | key, _ -> Or_error.errorf "Некорректное имя порта %s" key)
    |> Or_error.combine_errors
    >>= fun pairs ->
    (match Map.of_alist (module String) pairs with
     | `Ok devices -> Ok devices
     | `Duplicate_key key -> Or_error.errorf "Повтор устройства %s" key)
  | _ -> Or_error.error_string "devices должен быть объектом JSON"
;;

let decode json =
  try Ok (Raw.t_of_yojson json) with
  | Ppx_yojson_conv_lib.Yojson_conv.Of_yojson_error (reason, _) ->
    let detail =
      match reason with
      | Failure msg -> msg
      | exn -> Exn.to_string exn
    in
    Or_error.errorf "Ошибка схемы JSON. %s" detail
;;

let parse json =
  decode json
  >>= fun config ->
  decode_devices config.devices
  >>= fun devices ->
  let find key =
    match Map.find devices key with
    | Some name -> Ok name
    | None -> Or_error.errorf "Неизвестный порт %s" key
  in
  List.map config.routes ~f:(fun (r : Raw.route) ->
    if List.is_empty r.targets
    then Or_error.errorf "Нет получателей для %s" r.from
    else
      find r.from
      >>= fun source ->
      List.map r.targets ~f:(fun target ->
        find target >>| fun destination -> { Plan.source; destination })
      |> Or_error.combine_errors)
  |> Or_error.combine_errors
  >>= fun groups -> Plan.create (List.concat groups)
;;
