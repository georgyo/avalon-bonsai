open! Core

(* [Float.iround_nearest] rounds halves up, like JS [toFixed(0)] does for these
   non-negative values; a native [%.0f] would round halves to even. It is also total: the
   inputs are remote data, and under js_of_ocaml's 32-bit ints a wild count can push the
   percentage out of int range. *)
let percent (n : int) (d : int) : string option =
  if d <= 0
  then None
  else
    Float.iround_nearest (100. *. Float.of_int n /. Float.of_int d)
    |> Option.map ~f:(sprintf "%d%%")
;;

let playtime (secs : float) : string =
  let hours = secs /. 3600. in
  if Float.(hours > 1.)
  then sprintf "%.1f hours" hours
  else if Float.(secs > 60.)
  then (
    (* [secs <= 3600.] here, so the rounded minutes always fit an int. *)
    let minutes = Float.iround_nearest_exn (secs /. 60.) in
    sprintf "%d minutes" minutes)
  else "Less than a minute"
;;
