open! Core
open Avalon_core

(* Expected values are what the original client's formulas give:
   [(100 * n / d).toFixed(0) + '%'], [(seconds / 60).toFixed(0)] and
   [(seconds / 3600).toFixed(1)]. *)

let%test_unit "percent rounds to nearest, halves up" =
  [%test_result: string option list]
    (List.map
       [ 2, 3; 1, 3; 1, 8; 576, 1000; 424, 1000; 0, 5; 5, 5 ]
       ~f:(fun (n, d) -> Stats_format.percent n d))
    ~expect:(List.map [ "67%"; "33%"; "13%"; "58%"; "42%"; "0%"; "100%" ] ~f:Option.some)
;;

let%test_unit "percent is None without a denominator" =
  [%test_result: string option list]
    [ Stats_format.percent 0 0; Stats_format.percent 3 0; Stats_format.percent 3 (-1) ]
    ~expect:[ None; None; None ]
;;

let%test_unit "playtime picks hours, rounded minutes, or the floor text" =
  [%test_result: string list]
    (List.map
       [ 0.; 60.; 60.5; 90.; 119.; 1234.567; 3570.; 3600.; 3600.9; 5400.; 360000. ]
       ~f:Stats_format.playtime)
    ~expect:
      [ "Less than a minute"
      ; "Less than a minute"
      ; "1 minutes"
      ; "2 minutes"
      ; "2 minutes"
      ; "21 minutes"
      ; "60 minutes"
      ; "60 minutes"
      ; "1.0 hours"
      ; "1.5 hours"
      ; "100.0 hours"
      ]
;;

let%test_unit "playtime of NaN does not raise" =
  [%test_result: string] (Stats_format.playtime Float.nan) ~expect:"Less than a minute"
;;
