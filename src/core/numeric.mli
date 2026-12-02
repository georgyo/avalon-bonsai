(** Number conversions for values that arrive as JS doubles (Firestore numbers, HTTP
    statuses). *)

(** A total [Int.of_float]: truncates toward zero, saturates at [Int.max_value] /
    [Int.min_value] when out of range (including the infinities), and maps NaN to [0].

    OCaml ints are 32-bit under js_of_ocaml, so [Int.of_float] raises for NaN, the
    infinities and anything at or beyond 2{^ 31} in magnitude — and one such number would
    take the whole document parse down with it. *)
val int_of_float_saturating : float -> int
