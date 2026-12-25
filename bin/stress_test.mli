val command
  :  string Cmdliner.Term.t
  -> (unit -> unit Base.Or_error.t Lwt.t) Cmdliner.Cmd.t
