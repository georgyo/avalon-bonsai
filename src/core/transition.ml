open! Core
open Types

type event =
  | New_admin of admin
  | Users_changed
  | Game_started
  | Game_ended
  | Proposal_rejected of string
  | Mission_result
  | Proposal_approved of string
  | Team_proposed of string
[@@deriving sexp_of, equal]

let admin_events ~(old : lobby_data) ~(new_ : lobby_data) : event list =
  if String.equal old.admin.uid new_.admin.uid then [] else [ New_admin new_.admin ]
;;

let users_events ~(old : lobby_data) ~(new_ : lobby_data) : event list =
  let new_keys = String.Set.of_list (List.map new_.users ~f:fst) in
  if List.length old.users <> List.length new_.users
     || not (List.for_all old.users ~f:(fun (key, _) -> Set.mem new_keys key))
  then [ Users_changed ]
  else []
;;

let proposer_event (proposal : proposal option) ~(f : string -> event) : event list =
  Option.to_list (Option.map proposal ~f:(fun p -> f p.proposer))
;;

(* The event for having entered the phase the game is now in. Entering TEAM_PROPOSAL for
   the first proposal of a mission, or ASSASSINATION, is no event of its own: what led
   there is a finished mission, which [game_events] reports from the missions. *)
let phase_events (game : Game.t) : event list =
  match Game.phase game with
  | Team_proposal when game.current_proposal_idx > 0 ->
    proposer_event (Game.last_proposal game) ~f:(fun p -> Proposal_rejected p)
  | Mission_vote -> proposer_event game.current_proposal ~f:(fun p -> Proposal_approved p)
  | Proposal_vote -> proposer_event game.current_proposal ~f:(fun p -> Team_proposed p)
  | Team_proposal | Assassination | Unknown_phase _ -> []
;;

let completed_missions (game : game_data) : int =
  List.count game.missions ~f:(fun m -> not (equal_mission_state m.state M_pending))
;;

(* Whether the two snapshots are known to hold different games. With a stamp missing on
   either side — no game yet, or one that could not be read — nothing is known, and they
   are compared as one game; that can miss a restart, but never invents one mid-game. *)
let different_game ~(old : game_data) ~(new_ : game_data) : bool =
  match old.time_created, new_.time_created with
  | Some old, Some new_ -> not (String.equal old new_)
  | None, _ | _, None -> false
;;

let game_events ~(old : game_data) ~(new_ : game_data) : event list =
  (* A snapshot is the latest state, not the next write: one that arrives after the tab
     was suspended, or after the listen stream reconnected, can be many writes on. A
     cancel and restart then looks like ACTIVE -> ACTIVE, and a start and cancel like
     ENDED -> ENDED, so the state alone does not show that the game was replaced. *)
  if (not (equal_game_state old.state new_.state)) || different_game ~old ~new_
  then [ (if equal_game_state new_.state Active then Game_started else Game_ended) ]
  else if equal_game_state new_.state Active
  then (
    (* A mission result is read off the missions, not off the phase the game moved to: the
       write that finishes a mission moves on to TEAM_PROPOSAL or ASSASSINATION, but a
       client that was away during the mission comes back when the next leader has already
       proposed — to PROPOSAL_VOTE, from PROPOSAL_VOTE or MISSION_VOTE. *)
    let mission_result =
      if completed_missions new_ > completed_missions old then [ Mission_result ] else []
    in
    let phase =
      if equal_phase old.phase new_.phase
      then []
      else phase_events (Game.create new_ ~role_map:Avalonlib.role_map)
    in
    mission_result @ phase)
  else []
;;

let detect ~(old : lobby_data) ~(new_ : lobby_data) : event list =
  List.concat
    [ admin_events ~old ~new_
    ; users_events ~old ~new_
    ; game_events ~old:old.game ~new_:new_.game
    ]
;;

let adopts_game : event -> bool = function
  | Game_started | Game_ended -> true
  | New_admin _
  | Users_changed
  | Proposal_rejected _
  | Mission_result
  | Proposal_approved _
  | Team_proposed _ -> false
;;

type roster_change =
  | Left of string
  | Joined of string
[@@deriving sexp_of, equal]

let merge_player_list ~(current : string list) ~(users : string list)
  : string list * roster_change list
  =
  if List.is_empty current
  then users, []
  else (
    let left = Util.difference current users in
    let joined = Util.difference users current in
    ( Util.difference current left @ joined
    , List.map left ~f:(fun name -> Left name)
      @ List.map joined ~f:(fun name -> Joined name) ))
;;

let seat_like ~(last : string list) (current : string list) : string list =
  let present = String.Set.of_list current in
  let seated =
    List.stable_dedup (List.filter last ~f:(Set.mem present)) ~compare:String.compare
  in
  seated @ Util.difference current seated
;;
