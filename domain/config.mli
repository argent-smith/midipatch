(** Offline decoding of the routing configuration. *)

(** [parse json] expands device aliases and fan-out lists in file order. Schema
    errors, blank names, duplicate device keys, unknown references and empty
    target lists fail validation. The expanded graph must satisfy {!Plan.create}. No
    CoreMIDI ports need to be online.

    A minimal JSON configuration produces one edge from [Keys] to [Synth].

    {v
      {
        "devices": {"a": "Keys", "b": "Synth"},
        "routes": [{"from": "a", "to": ["b"]}]
      }
    v} *)
val parse : Yojson.Safe.t -> Plan.t Base.Or_error.t
