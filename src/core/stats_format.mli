(** Text for the numbers in the stats table, matching the original client's rounding
    ([toFixed], which rounds to nearest) rather than truncating. *)

(** [percent n d] is [n / d] as a whole-number percentage, e.g.
    [percent 2 3 = Some "67%"]. [None] when there is nothing to divide by ([d <= 0]) or
    the result does not fit an int. *)
val percent : int -> int -> string option

(** Total playtime, from seconds: ["1.5 hours"] above one hour, whole ["42 minutes"] above
    one minute, ["Less than a minute"] otherwise (including a NaN input). *)
val playtime : float -> string
