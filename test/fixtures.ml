open! Core
open Avalon_core
open Types

(** Hand-built game_data fixtures for the pure-logic tests. The 5-player layout mirrors
    the e2e games: ALICE=MERLIN, BOB=PERCIVAL, CARL=LOYAL FOLLOWER (good); DAVE=MORGANA,
    EVE=ASSASSIN (evil). *)

let role_map = Avalonlib.role_map
let players = [ "ALICE"; "BOB"; "CARL"; "DAVE"; "EVE" ]

let roles_assignment : role_assignment list =
  [ { name = "ALICE"; role = "MERLIN"; assassin = false }
  ; { name = "BOB"; role = "PERCIVAL"; assassin = false }
  ; { name = "CARL"; role = "LOYAL FOLLOWER"; assassin = false }
  ; { name = "DAVE"; role = "MORGANA"; assassin = false }
  ; { name = "EVE"; role = "ASSASSIN"; assassin = true }
  ]
;;

let role_names = [ "MERLIN"; "PERCIVAL"; "LOYAL FOLLOWER"; "MORGANA"; "ASSASSIN" ]

let approved (proposer : string) (team : string list) : proposal =
  { proposer; team; votes = players; state = Approved }
;;

let pending (proposer : string) : proposal =
  { proposer; team = []; votes = []; state = Pending }
;;

let rejected (proposer : string) (team : string list) : proposal =
  { proposer; team; votes = []; state = Rejected }
;;

(* like [approved]/[rejected] but with explicit approval votes, for games whose player
   list is not the 5-player [players] (or for rejected proposals that still had voters). *)
let approved_by (votes : string list) (proposer : string) (team : string list) : proposal =
  { proposer; team; votes; state = Approved }
;;

let rejected_by (votes : string list) (proposer : string) (team : string list) : proposal =
  { proposer; team; votes; state = Rejected }
;;

let all_true (team : string list) : bool String.Map.t =
  String.Map.of_alist_exn (List.map team ~f:(fun n -> n, true))
;;

let success ~size ~team ~proposer : mission =
  { state = Success
  ; team
  ; team_size = size
  ; fails_required = 1
  ; num_fails = 0
  ; proposals = [ approved proposer team ]
  }
;;

let pending_mission ~size : mission =
  { state = M_pending
  ; team = []
  ; team_size = size
  ; fails_required = 1
  ; num_fails = 0
  ; proposals = []
  }
;;

let make_mission ?(fails_required = 1) ?(num_fails = 0) ~state ~size ~team ~proposals ()
  : mission
  =
  { state; team; team_size = size; fails_required; num_fails; proposals }
;;

(* A failed mission (one fail vote) whose first proposal was approved by all five
   [players]. *)
let fail ~team ~proposer : mission =
  make_mission
    ~state:Fail
    ~num_fails:1
    ~size:(List.length team)
    ~team
    ~proposals:[ approved proposer team ]
    ()
;;

(* Like [success] but approved by exactly the team members, for games whose player list is
   not the 5-player [players]. *)
let success_by_team ~size ~team ~proposer : mission =
  make_mission ~state:Success ~size ~team ~proposals:[ approved_by team proposer team ] ()
;;

(* A completed good win in which evil was never sent on a mission (good teams only). With
   MERLIN in the game a good win always goes through the assassination, so the outcome
   names the assassin's (wrong) target: CARL, a loyal follower, which earns no badge. *)
let good_win : game_data =
  let mission_votes =
    [ all_true [ "ALICE"; "BOB" ]
    ; all_true [ "ALICE"; "BOB"; "CARL" ]
    ; all_true [ "ALICE"; "BOB" ]
    ]
  in
  { state = Game_ended
  ; (* GOOD_WIN is an outcome state, not a phase; the real end-of-game phase for a lobby
       with an assassin is ASSASSINATION (server/types.ts). *)
    phase = Assassination
  ; players
  ; roles = role_names
  ; missions =
      [ success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE"
      ; success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
      ; success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"CARL"
      ; pending_mission ~size:3
      ; pending_mission ~size:3
      ]
  ; outcome =
      Some
        { state = Good_win
        ; message = "Good wins!"
        ; assassinated = Some "CARL"
        ; roles = roles_assignment
        ; votes = mission_votes
        }
  ; in_game_log = false
  ; time_created = None
  }
;;

(* The ASSASSINATION phase as the server leaves it after the third successful mission
   (server/avalon-server.ts, [succeededMissions == 3] with MERLIN in the game): the game
   is still ACTIVE with no outcome, and the next mission is PENDING with NO proposals,
   because none is appended once the missions are decided. *)
let assassination_phase : game_data =
  { good_win with state = Active; phase = Assassination; outcome = None }
;;

(* A completed EVIL win by assassination: good ran 3 successful missions (evil rode along
   without failing), then the assassin (EVE) correctly killed Merlin (ALICE). Includes a
   couple of rejected proposals so rejection/curse detectors have data. *)
let evil_win : game_data =
  let m1 : mission =
    { state = Success
    ; team = [ "ALICE"; "BOB" ]
    ; team_size = 2
    ; fails_required = 1
    ; num_fails = 0
    ; proposals =
        [ rejected "DAVE" [ "DAVE"; "EVE" ]; approved "ALICE" [ "ALICE"; "BOB" ] ]
    }
  in
  let m2 = success ~size:3 ~team:[ "BOB"; "CARL"; "DAVE" ] ~proposer:"BOB" in
  let m3 : mission =
    { state = Success
    ; team = [ "ALICE"; "DAVE" ]
    ; team_size = 2
    ; fails_required = 1
    ; num_fails = 0
    ; proposals =
        [ rejected "EVE" [ "DAVE"; "EVE" ]; approved "CARL" [ "ALICE"; "DAVE" ] ]
    }
  in
  { state = Game_ended
  ; phase = Assassination
  ; players
  ; roles = role_names
  ; missions = [ m1; m2; m3; pending_mission ~size:3; pending_mission ~size:3 ]
  ; outcome =
      Some
        { state = Evil_win
        ; message = "Evil wins!"
        ; assassinated = Some "ALICE"
        ; roles = roles_assignment
        ; votes =
            [ all_true [ "ALICE"; "BOB" ]
            ; all_true [ "BOB"; "CARL"; "DAVE" ]
            ; all_true [ "ALICE"; "DAVE" ]
            ]
        }
  ; in_game_log = false
  ; time_created = None
  }
;;

(* A completed EVIL win by five rejected proposals in a row, after the given completed
   missions (none: the table never agreed on mission 1). Shaped as the server writes it
   (server/avalon-server.ts, the [proposalIndex == 4] branch): the stuck mission stays
   PENDING with no team and five REJECTED proposals, nobody was assassinated, and the
   phase is left at PROPOSAL_VOTE because ending the game does not touch it. The stuck
   mission's proposers follow the seat order from the seat after the last completed
   mission's proposer (ALICE when there is none); each proposes themselves and the next
   seats, and only the proposer and the next seat approve (2 of 5, short of a majority).
   [outcome.votes] stays empty: nothing in the pure logic reads it. *)
let rejection_loss_after (completed : mission list) : game_data =
  let n = List.length players in
  let start =
    match List.last completed with
    | None -> 0
    | Some m ->
      let last = (List.last_exn m.proposals).proposer in
      fst (List.findi_exn players ~f:(fun _ p -> String.equal p last)) + 1
  in
  let stuck size =
    make_mission
      ~state:M_pending
      ~size
      ~team:[]
      ~proposals:
        (List.init 5 ~f:(fun i ->
           let seat k = List.nth_exn players ((start + i + k) % n) in
           rejected_by [ seat 0; seat 1 ] (seat 0) (List.init size ~f:seat)))
      ()
  in
  let missions =
    match List.drop [ 2; 3; 2; 3; 3 ] (List.length completed) with
    | size :: later ->
      completed @ (stuck size :: List.map later ~f:(fun size -> pending_mission ~size))
    | [] -> completed
  in
  { state = Game_ended
  ; phase = Proposal_vote
  ; players
  ; roles = role_names
  ; missions
  ; outcome =
      Some
        { state = Evil_win
        ; message = "Five team proposals in a row rejected"
        ; assassinated = None
        ; roles = roles_assignment
        ; votes = []
        }
  ; in_game_log = false
  ; time_created = None
  }
;;

let five_rejection_loss : game_data = rejection_loss_after []

(* A completed good win contrived so two proposers (ALICE, BOB) each have exactly two
   "perfect" (all-good) proposals and no bad ones — a TIE. The "Actual Merlin" badge must
   deterministically name the earliest-seated of the two (ALICE). Guards the
   psychic_powers tie-break. *)
let psychic_tie : game_data =
  let m ~proposals : mission =
    { state = Success
    ; team = [ "ALICE"; "BOB" ]
    ; team_size = 2
    ; fails_required = 1
    ; num_fails = 0
    ; proposals
    }
  in
  { state = Game_ended
  ; phase = Assassination
  ; players
  ; roles = role_names
  ; missions =
      [ m
          ~proposals:
            [ rejected "ALICE" [ "ALICE"; "CARL" ]; approved "ALICE" [ "ALICE"; "BOB" ] ]
      ; m
          ~proposals:
            [ rejected "BOB" [ "BOB"; "CARL" ]; approved "BOB" [ "ALICE"; "BOB" ] ]
      ; m ~proposals:[ approved "CARL" [ "ALICE"; "BOB" ] ]
      ; pending_mission ~size:3
      ; pending_mission ~size:3
      ]
  ; outcome =
      Some
        { state = Good_win
        ; message = "Good wins!"
        ; assassinated = Some "CARL"
        ; roles = roles_assignment
        ; votes =
            [ all_true [ "ALICE"; "BOB" ]
            ; all_true [ "ALICE"; "BOB" ]
            ; all_true [ "ALICE"; "BOB" ]
            ]
        }
  ; in_game_log = false
  ; time_created = None
  }
;;

(* ----- 7-player fixtures (3 evil, mission 4 requires TWO fails) ----- *)

let seven_players = [ "ALICE"; "BOB"; "CARL"; "DAVE"; "EVE"; "FRAN"; "GREG" ]

let seven_roles_assignment : role_assignment list =
  [ { name = "ALICE"; role = "MERLIN"; assassin = false }
  ; { name = "BOB"; role = "PERCIVAL"; assassin = false }
  ; { name = "CARL"; role = "LOYAL FOLLOWER"; assassin = false }
  ; { name = "DAVE"; role = "MORGANA"; assassin = false }
  ; { name = "EVE"; role = "ASSASSIN"; assassin = true }
  ; { name = "FRAN"; role = "LOYAL FOLLOWER"; assassin = false }
  ; { name = "GREG"; role = "MORDRED"; assassin = false }
  ]
;;

let seven_role_names =
  [ "MERLIN"
  ; "PERCIVAL"
  ; "LOYAL FOLLOWER"
  ; "MORGANA"
  ; "ASSASSIN"
  ; "LOYAL FOLLOWER"
  ; "MORDRED"
  ]
;;

(* A completed 7-player game with the given missions; badge detectors only read
   [outcome.state], [outcome.roles], and [outcome.assassinated], so [votes] stays empty. *)
let seven_game ~(missions : mission list) ~(outcome_state : outcome_state) : game_data =
  { state = Game_ended
  ; phase = Assassination
  ; players = seven_players
  ; roles = seven_role_names
  ; missions
  ; outcome =
      Some
        { state = outcome_state
        ; message = "Game over"
        ; assassinated = None
        ; roles = seven_roles_assignment
        ; votes = []
        }
  ; in_game_log = false
  ; time_created = None
  }
;;

(* 7-player mission ladder (sizes 2,3,3,4,4) where mission 4 requires TWO fails. Good wins
   3-2. On mission 4 all three evil players (DAVE, EVE, GREG) went together and produced
   exactly the two required fails — perfect coordination, not over-failing. *)
let seven_two_fail : game_data =
  let m1 =
    make_mission
      ~state:Success
      ~size:2
      ~team:[ "ALICE"; "BOB" ]
      ~proposals:
        [ approved_by [ "ALICE"; "BOB"; "CARL"; "DAVE" ] "ALICE" [ "ALICE"; "BOB" ] ]
      ()
  in
  let m2 =
    make_mission
      ~state:Fail
      ~num_fails:1
      ~size:3
      ~team:[ "BOB"; "CARL"; "DAVE" ]
      ~proposals:
        [ approved_by [ "BOB"; "CARL"; "DAVE"; "EVE" ] "BOB" [ "BOB"; "CARL"; "DAVE" ] ]
      ()
  in
  let m3 =
    make_mission
      ~state:Success
      ~size:3
      ~team:[ "ALICE"; "BOB"; "FRAN" ]
      ~proposals:
        [ approved_by [ "ALICE"; "BOB"; "CARL"; "FRAN" ] "CARL" [ "ALICE"; "BOB"; "FRAN" ]
        ]
      ()
  in
  let m4 =
    make_mission
      ~state:Fail
      ~fails_required:2
      ~num_fails:2
      ~size:4
      ~team:[ "ALICE"; "DAVE"; "EVE"; "GREG" ]
      ~proposals:
        [ approved_by
            [ "DAVE"; "EVE"; "GREG"; "ALICE" ]
            "DAVE"
            [ "ALICE"; "DAVE"; "EVE"; "GREG" ]
        ]
      ()
  in
  let m5 =
    make_mission
      ~state:Success
      ~size:4
      ~team:[ "ALICE"; "BOB"; "CARL"; "FRAN" ]
      ~proposals:
        [ approved_by
            [ "ALICE"; "BOB"; "CARL"; "FRAN" ]
            "EVE"
            [ "ALICE"; "BOB"; "CARL"; "FRAN" ]
        ]
      ()
  in
  seven_game ~missions:[ m1; m2; m3; m4; m5 ] ~outcome_state:Good_win
;;

(* ----- 10-player fixtures (4 evil, mission sizes 3,4,4,5,5, mission 4 requires TWO
   fails) ----- *)

let ten_players =
  [ "ALICE"; "BOB"; "CARL"; "DAVE"; "EVE"; "FRAN"; "GREG"; "HEIDI"; "IVAN"; "JUDY" ]
;;

let ten_roles_assignment : role_assignment list =
  [ { name = "ALICE"; role = "MERLIN"; assassin = false }
  ; { name = "BOB"; role = "PERCIVAL"; assassin = false }
  ; { name = "CARL"; role = "LOYAL FOLLOWER"; assassin = false }
  ; { name = "DAVE"; role = "MORGANA"; assassin = false }
  ; { name = "EVE"; role = "ASSASSIN"; assassin = true }
  ; { name = "FRAN"; role = "LOYAL FOLLOWER"; assassin = false }
  ; { name = "GREG"; role = "MORDRED"; assassin = false }
  ; { name = "HEIDI"; role = "LOYAL FOLLOWER"; assassin = false }
  ; { name = "IVAN"; role = "LOYAL FOLLOWER"; assassin = false }
  ; { name = "JUDY"; role = "OBERON"; assassin = false }
  ]
;;

(* A completed 10-player EVIL win by three failed missions (S,F,F,S,F), each mission
   approved on its first proposal by a 6-of-10 majority. Mission 3 is all four evil
   players together; mission 4, the two-fail mission, survives GREG's single fail vote;
   mission 5 is one of the two largest (5 players). The phase stays at MISSION_VOTE, where
   the third fail ended the game. *)
let ten_evil_win : game_data =
  let m ?fails_required ?num_fails ~state ~proposer team =
    make_mission
      ?fails_required
      ?num_fails
      ~state
      ~size:(List.length team)
      ~team
      ~proposals:[ approved_by (List.take ten_players 6) proposer team ]
      ()
  in
  { state = Game_ended
  ; phase = Mission_vote
  ; players = ten_players
  ; roles = List.map ten_roles_assignment ~f:(fun ra -> ra.role)
  ; missions =
      [ m ~state:Success ~proposer:"IVAN" [ "ALICE"; "BOB"; "CARL" ]
      ; m ~state:Fail ~num_fails:1 ~proposer:"JUDY" [ "ALICE"; "BOB"; "DAVE"; "EVE" ]
      ; m ~state:Fail ~num_fails:3 ~proposer:"ALICE" [ "DAVE"; "EVE"; "GREG"; "JUDY" ]
      ; m
          ~state:Success
          ~fails_required:2
          ~num_fails:1
          ~proposer:"BOB"
          [ "ALICE"; "BOB"; "CARL"; "FRAN"; "GREG" ]
      ; m
          ~state:Fail
          ~num_fails:1
          ~proposer:"CARL"
          [ "ALICE"; "BOB"; "HEIDI"; "IVAN"; "JUDY" ]
      ]
  ; outcome =
      Some
        { state = Evil_win
        ; message = "Three failed missions"
        ; assassinated = None
        ; roles = ten_roles_assignment
        ; votes = []
        }
  ; in_game_log = false
  ; time_created = None
  }
;;

(* An in-progress game: mission 1, first proposal pending, proposed by ALICE. *)
let mid_game : game_data =
  { state = Active
  ; (* TEAM_SELECTION was never a real token; the proposal phase is TEAM_PROPOSAL. *)
    phase = Team_proposal
  ; players
  ; roles = role_names
  ; missions =
      ({ state = M_pending
       ; team = []
       ; team_size = 2
       ; fails_required = 1
       ; num_fails = 0
       ; proposals = [ pending "ALICE" ]
       }
       : mission)
      :: List.map [ 3; 2; 3; 3 ] ~f:(fun size -> pending_mission ~size)
  ; outcome = None
  ; in_game_log = false
  ; time_created = None
  }
;;
