(** Command for comparing the two forwarding backends on virtual endpoints. *)

(** [run ~sleep] warms each backend with one probe and prints statistics for 500
    further probes in microseconds. [sleep] takes seconds. The first failed
    measurement stops the comparison. *)
val run : sleep:(float -> unit) -> unit Base.Or_error.t
