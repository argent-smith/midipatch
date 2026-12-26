val term
  :  string Cmdliner.Term.t
  -> (sleep:(float -> unit) -> unit Base.Or_error.t) Cmdliner.Term.t
