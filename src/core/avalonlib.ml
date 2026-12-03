open! Core
open Types

(** Port of common/avalonlib.ts: the canonical role list and team sizing.

    The role descriptions are display text only (the server deals role names), and four of
    them deliberately differ from the TS source: MORGANA, MORDRED, EVIL MINION and
    ASSASSIN end with a full stop, as the other four do, because the role sheet shows the
    description as a sentence among sentences. *)

let roles : role list =
  [ { name = "MERLIN"
    ; team = Good
    ; sees = [ "MORGANA"; "OBERON"; "ASSASSIN"; "EVIL MINION" ]
    ; description =
        "Merlin sees all evil people (except for Mordred), but can also be assassinated."
    ; selectable = true
    ; filler = false
    ; default_selected = true
    ; assassination_priority = None
    }
  ; { name = "PERCIVAL"
    ; team = Good
    ; sees = [ "MERLIN"; "MORGANA" ]
    ; description =
        "Percival can see Merlin and Morgana but does not know which one is which."
    ; selectable = true
    ; filler = false
    ; default_selected = true
    ; assassination_priority = None
    }
  ; { name = "LOYAL FOLLOWER"
    ; team = Good
    ; sees = []
    ; description = "Loyal Follower is a genuinely good person."
    ; selectable = false
    ; filler = true
    ; default_selected = false
    ; assassination_priority = None
    }
  ; { name = "MORGANA"
    ; team = Evil
    ; sees = [ "MORDRED"; "ASSASSIN"; "EVIL MINION" ]
    ; description =
        "Morgana appears indistinguishable from Merlin to Percival. She sees other evil \
         people (except Oberon)."
    ; selectable = true
    ; filler = false
    ; default_selected = true
    ; assassination_priority = Some 2
    }
  ; { name = "MORDRED"
    ; team = Evil
    ; sees = [ "MORGANA"; "ASSASSIN"; "EVIL MINION" ]
    ; description =
        "Mordred is invisible to Merlin. Mordred can see other evil people (except \
         Oberon)."
    ; selectable = true
    ; filler = false
    ; default_selected = false
    ; assassination_priority = Some 3
    }
  ; { name = "OBERON"
    ; team = Evil
    ; sees = []
    ; description =
        "Oberon does not see anyone on his team and his teammates do not see him."
    ; selectable = true
    ; filler = false
    ; default_selected = false
    ; assassination_priority = Some 1
    }
  ; { name = "EVIL MINION"
    ; team = Evil
    ; sees = [ "MORGANA"; "MORDRED"; "ASSASSIN"; "EVIL MINION" ]
    ; description =
        "Evil Minion is pretty evil. He can see other evil people (except Oberon)."
    ; selectable = false
    ; filler = true
    ; default_selected = false
    ; assassination_priority = Some 4
    }
  ; { name = "ASSASSIN"
    ; team = Evil
    ; sees = [ "MORGANA"; "MORDRED"; "EVIL MINION" ]
    ; description =
        "The same as Evil Minion, but guaranteed to be the Assassin. They can see other \
         evil people (except Oberon)."
    ; selectable = true
    ; filler = false
    ; default_selected = false
    ; assassination_priority = Some 10
    }
  ]
;;

let role_map : role String.Map.t =
  String.Map.of_alist_exn (List.map roles ~f:(fun r -> r.name, r))
;;

let selectable_roles : role list = List.filter roles ~f:(fun r -> r.selectable)

let selected_role_names (selected : String.Set.t) : string list =
  List.filter_map selectable_roles ~f:(fun r ->
    if Set.mem selected r.name then Some r.name else None)
;;

(** Index of a role name in the canonical [roles] order (for stable sorting). *)
let role_index (name : string) : int =
  match List.findi roles ~f:(fun _ r -> String.equal r.name name) with
  | Some (i, _) -> i
  | None -> -1
;;

let get_num_evil_for_game_size (num_players : int) : int option =
  match num_players with
  | 5 -> Some 2
  | 6 -> Some 2
  | 7 -> Some 3
  | 8 -> Some 3
  | 9 -> Some 3
  | 10 -> Some 4
  | _ -> None
;;

(* ---- names and lobby codes: validateName and validateLobbyId in the server ---- *)

let max_name_length = 20
let is_letters s = String.for_all s ~f:(fun c -> Char.( >= ) c 'A' && Char.( <= ) c 'Z')

let name_error (name : string) : string option =
  if String.is_empty name
  then Some "Name is required"
  else if not (is_letters name)
  then Some "Name must contain only letters (A-Z)"
  else if String.length name > max_name_length
  then Some "Name must be 20 characters or fewer"
  else if Map.mem role_map name
  then Some "Name cannot be a role name"
  else None
;;

let is_lobby_code (code : string) : bool = String.length code = 3 && is_letters code

let lobby_code_error (code : string) : string option =
  if String.length code <= 3 && is_letters code
  then None
  else Some "Lobby code is 3 letters (A-Z)"
;;

(* ---- what the server deals (makeTeam in server/avalon-server.ts) ---- *)

let dropped_roles ~num_players ~(selected : string list) : string list =
  match get_num_evil_for_game_size num_players with
  | None -> []
  | Some num_evil ->
    let overflow team ~seats =
      List.filter roles ~f:(fun r ->
        equal_team r.team team && List.mem selected r.name ~equal:String.equal)
      |> Fn.flip List.drop seats
      |> List.filter_map ~f:(fun r -> if r.filler then None else Some r.name)
    in
    overflow Evil ~seats:num_evil @ overflow Good ~seats:(num_players - num_evil)
;;
