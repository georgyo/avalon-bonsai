open! Core

let int_of_float_saturating (f : float) : int =
  match Float.iround_towards_zero f with
  | Some i -> i
  | None ->
    if Float.is_nan f then 0 else if Float.(f > 0.) then Int.max_value else Int.min_value
;;
