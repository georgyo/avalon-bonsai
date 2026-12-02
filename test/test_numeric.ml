open! Core
open Avalon_core

let%test_unit "int_of_float_saturating truncates in-range values toward zero" =
  let f = Numeric.int_of_float_saturating in
  [%test_result: int list]
    (List.map [ 0.; 3.; 3600.9; -1.9; 0.5; -0.5; 2147483647.5 ] ~f)
    ~expect:[ 0; 3; 3600; -1; 0; 0; 2147483647 ]
;;

(* The inputs [Int.of_float] raises on. The out-of-range ones are chosen beyond the 63-bit
   native range so the test means the same here as under js_of_ocaml's 32-bit ints. *)
let%test_unit "int_of_float_saturating is total: NaN is 0, out of range saturates" =
  let f = Numeric.int_of_float_saturating in
  [%test_result: int list]
    (List.map [ Float.nan; Float.infinity; 1e30; Float.neg_infinity; -1e30 ] ~f)
    ~expect:[ 0; Int.max_value; Int.max_value; Int.min_value; Int.min_value ]
;;
