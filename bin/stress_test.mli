(** Command-line construction for passive and active MIDI Clock measurements. *)

(** [term config] combines a configuration path term with capture options. Evaluating
    the term produces a command accepting a sleep function in seconds. Only the
    explicit [--send] option enables transmission, after the baseline has passed
    validation. *)
val term
  :  string Cmdliner.Term.t
  -> (sleep:(float -> unit) -> unit Base.Or_error.t) Cmdliner.Term.t
