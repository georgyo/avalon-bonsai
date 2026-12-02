open! Core
open Avalon_core

let lines l = String.concat ~sep:"\n" l

let%test_unit "evil count by game size" =
  let actual =
    lines
      (List.map [ 3; 4; 5; 6; 7; 8; 9; 10; 11 ] ~f:(fun n ->
         sprintf
           "%2d -> %s"
           n
           (Option.value_map
              (Avalonlib.get_num_evil_for_game_size n)
              ~default:"none"
              ~f:Int.to_string)))
  in
  [%test_result: string]
    actual
    ~expect:
      (lines
         [ " 3 -> none"
         ; " 4 -> none"
         ; " 5 -> 2"
         ; " 6 -> 2"
         ; " 7 -> 3"
         ; " 8 -> 3"
         ; " 9 -> 3"
         ; "10 -> 4"
         ; "11 -> none"
         ])
;;

let%test_unit "role catalog invariants" =
  let actual =
    lines
      [ sprintf
          "roles=%d selectable=%d map=%d"
          (List.length Avalonlib.roles)
          (List.length Avalonlib.selectable_roles)
          (Map.length Avalonlib.role_map)
      ; sprintf
          "index: MERLIN=%d ASSASSIN=%d UNKNOWN=%d"
          (Avalonlib.role_index "MERLIN")
          (Avalonlib.role_index "ASSASSIN")
          (Avalonlib.role_index "NOPE")
      ]
  in
  [%test_result: string]
    actual
    ~expect:
      (lines [ "roles=8 selectable=6 map=8"; "index: MERLIN=0 ASSASSIN=7 UNKNOWN=-1" ])
;;

let%test_unit "the roles sent to start a game are the choosable ones, in catalog order" =
  let names roles =
    String.concat ~sep:"," (Avalonlib.selected_role_names (String.Set.of_list roles))
  in
  (* what is selected after a default 5-player game (the server dealt in the two fillers)
     once the admin has ticked ASSASSIN for the rematch *)
  [%test_result: string]
    (names
       [ "ASSASSIN"; "EVIL MINION"; "MORGANA"; "LOYAL FOLLOWER"; "PERCIVAL"; "MERLIN" ])
    ~expect:"MERLIN,PERCIVAL,MORGANA,ASSASSIN";
  [%test_result: string] (names [ "OBERON"; "NOPE"; "MORDRED" ]) ~expect:"MORDRED,OBERON";
  [%test_result: string] (names [ "LOYAL FOLLOWER"; "EVIL MINION" ]) ~expect:"";
  [%test_result: string] (names []) ~expect:"";
  (* every choosable role can be sent, and nothing else ever is *)
  [%test_result: string]
    (names (List.map Avalonlib.roles ~f:(fun r -> r.name)))
    ~expect:
      (String.concat ~sep:"," (List.map Avalonlib.selectable_roles ~f:(fun r -> r.name)))
;;

let%test_unit "only evil roles carry an assassination priority" =
  let actual =
    lines
      (List.map Avalonlib.roles ~f:(fun r ->
         sprintf
           "%-15s %-5s prio=%s"
           r.name
           (Types.team_to_string r.team)
           (Option.value_map r.assassination_priority ~default:"-" ~f:Int.to_string)))
  in
  [%test_result: string]
    actual
    ~expect:
      (lines
         [ "MERLIN          good  prio=-"
         ; "PERCIVAL        good  prio=-"
         ; "LOYAL FOLLOWER  good  prio=-"
         ; "MORGANA         evil  prio=2"
         ; "MORDRED         evil  prio=3"
         ; "OBERON          evil  prio=1"
         ; "EVIL MINION     evil  prio=4"
         ; "ASSASSIN        evil  prio=10"
         ])
;;

(* The role table is a wire contract, not just data: the names are the tokens the server
   and Firestore use, [selectable]/[default_selected] decide which roles the lobby offers
   and sends when a game starts, and [filler]/[sees] document what the server deals.
   Pinned row by row against common/avalonlib.ts ([selected] there is [default_selected]
   here), so adding or editing a role has to touch this test. *)
let%test_unit "role catalog mirrors common/avalonlib.ts" =
  let flag b name = if b then name else "-" in
  let actual =
    lines
      (List.map Avalonlib.roles ~f:(fun r ->
         sprintf
           "%-14s %s %s %s sees: %s"
           r.name
           (flag r.selectable "selectable")
           (flag r.default_selected "default")
           (flag r.filler "filler")
           (String.concat ~sep:", " r.sees)))
  in
  [%test_result: string]
    actual
    ~expect:
      (lines
         [ "MERLIN         selectable default - sees: MORGANA, OBERON, ASSASSIN, EVIL \
            MINION"
         ; "PERCIVAL       selectable default - sees: MERLIN, MORGANA"
         ; "LOYAL FOLLOWER - - filler sees: "
         ; "MORGANA        selectable default - sees: MORDRED, ASSASSIN, EVIL MINION"
         ; "MORDRED        selectable - - sees: MORGANA, ASSASSIN, EVIL MINION"
         ; "OBERON         selectable - - sees: "
         ; "EVIL MINION    - - filler sees: MORGANA, MORDRED, ASSASSIN, EVIL MINION"
         ; "ASSASSIN       selectable - - sees: MORGANA, MORDRED, EVIL MINION"
         ])
;;

(* What the lobby shows as toggles, in order, and which of them a fresh lobby starts with
   (the role set sent to the server when the admin changes nothing). *)
let%test_unit "selectable roles and the default selection" =
  let names = List.map ~f:(fun (r : Types.role) -> r.name) in
  [%test_result: string list]
    (names Avalonlib.selectable_roles)
    ~expect:[ "MERLIN"; "PERCIVAL"; "MORGANA"; "MORDRED"; "OBERON"; "ASSASSIN" ];
  [%test_result: string list]
    (names (List.filter Avalonlib.roles ~f:(fun r -> r.default_selected)))
    ~expect:[ "MERLIN"; "PERCIVAL"; "MORGANA" ]
;;

(* The role sheet prints a role's description between full sentences ("You are on the evil
   team." ... "You see BOB."), so each one is a full sentence too. *)
let%test_unit "every role description ends with a full stop" =
  [%test_result: string list]
    (List.filter_map Avalonlib.roles ~f:(fun r ->
       if String.is_suffix r.description ~suffix:"." then None else Some r.name))
    ~expect:[]
;;
