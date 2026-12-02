open! Core

(** Port of the [Array.prototype.joinWithAnd] helper from the original client: [] -> "",
    [a] -> "a", [a;b] -> "a and b", [a;b;c] -> "a, b and c". *)
let join_with_and (items : string list) : string =
  match items with
  | [] -> ""
  | [ x ] -> x
  | _ ->
    let rev = List.rev items in
    let last = List.hd_exn rev in
    let init = List.rev (List.tl_exn rev) in
    String.concat ~sep:", " init ^ " and " ^ last
;;

(** lodash [difference]: elements of [a] not in [b], preserving order of [a]. *)
let difference (a : string list) (b : string list) : string list =
  let b_set = String.Set.of_list b in
  List.filter a ~f:(fun x -> not (Set.mem b_set x))
;;

(* ---- seating order ---- *)

let move_to (l : string list) ~name ~target_idx : string list =
  if not (List.mem l name ~equal:String.equal)
  then l
  else (
    let without = List.filter l ~f:(fun p -> not (String.equal p name)) in
    let idx = Int.max 0 (Int.min target_idx (List.length without)) in
    List.take without idx @ [ name ] @ List.drop without idx)
;;

let move_adjacent (l : string list) ~name ~dir : string list =
  match List.findi l ~f:(fun _ p -> String.equal p name) with
  | None -> l
  | Some (i, _) ->
    let i =
      match dir with
      | `Up -> i - 1
      | `Down -> i
    in
    (match List.nth l i, List.nth l (i + 1) with
     | Some a, Some b ->
       List.mapi l ~f:(fun j x -> if j = i then b else if j = i + 1 then a else x)
     | _ -> l)
;;
