open! Core
open Avalon_core
open Types

type write =
  { label : string
  ; game_no : int
  ; events : Transition.event list
  ; data : lobby_data
  }

let names =
  [ "ALICE"; "BOB"; "CARL"; "DAVE"; "EVE"; "FRAN"; "GREG"; "HANK"; "IVY"; "JUDE" ]
;;

let mission_sizes = function
  | 5 -> [ 2; 3; 2; 3; 3 ]
  | 6 -> [ 2; 3; 4; 3; 4 ]
  | 7 -> [ 2; 3; 3; 4; 4 ]
  | _ -> [ 3; 4; 4; 5; 5 ]
;;

(* [proposalTemplate]: the seat after [after] proposes next. *)
let next_proposal (players : string list) ~(after : string) : proposal =
  let seat, _ = List.findi_exn players ~f:(fun _ p -> String.equal p after) in
  { proposer = List.nth_exn players ((seat + 1) % List.length players)
  ; team = []
  ; votes = []
  ; state = Pending
  }
;;

let shuffle rs l = List.permute l ~random_state:rs
let chance rs p = Float.( < ) (Random.State.float rs 1.) p
let set_nth l i ~f = List.mapi l ~f:(fun k x -> if k = i then f x else x)

exception Game_canceled

(* One game, from [startGame] to the write that ends it. Every write that leaves the game
   active goes through [write], which may follow it with a [cancelGame]. *)
let play_game rs ~game_no ~(roster : string list) ~emit =
  let n = List.length roster in
  let players = shuffle rs roster in
  let num_evil = Option.value_exn (Avalonlib.get_num_evil_for_game_size n) in
  let evil = List.take (shuffle rs players) num_evil in
  let with_merlin = chance rs 0.7 in
  let roles =
    let pad specials ~filler ~len =
      List.take (specials @ List.init len ~f:(fun _ -> filler)) len
    in
    pad [ "MORGANA" ] ~filler:"EVIL MINION" ~len:num_evil
    @ pad
        (if with_merlin then [ "MERLIN"; "PERCIVAL" ] else [])
        ~filler:"LOYAL FOLLOWER"
        ~len:(n - num_evil)
  in
  let missions =
    List.mapi (mission_sizes n) ~f:(fun i team_size : mission ->
      { state = M_pending
      ; team = []
      ; team_size
      ; fails_required = (if i = 3 && n >= 7 then 2 else 1)
      ; num_fails = 0
      ; proposals =
          (if i = 0
           then
             [ next_proposal
                 players
                 ~after:(List.random_element_exn players ~random_state:rs)
             ]
           else [])
      })
  in
  let game : game_data ref =
    ref
      { state = Active
      ; phase = Team_proposal
      ; players
      ; roles
      ; missions
      ; outcome = None
      ; in_game_log = false
      ; (* [FieldValue.serverTimestamp ()]: a later time for each game *)
        time_created = Some (sprintf "%d.000000000" (1_700_000_000 + (600 * game_no)))
      }
  in
  let finish ~label outcome_state =
    game
    := { !game with
         state = Game_ended
       ; outcome =
           Some
             { state = outcome_state
             ; message = label
             ; assassinated = None
             ; roles = []
             ; votes = []
             }
       };
    emit ~label ~events:[ Transition.Game_ended ] !game
  in
  let cancel_after = if chance rs 0.4 then Random.State.int rs 40 else Int.max_value in
  let writes = ref 0 in
  let write ~label ~events =
    emit ~label ~events !game;
    incr writes;
    if !writes > cancel_after
    then (
      (* [endGameTxn] sets the state and the outcome only: a canceled game keeps the phase
         it was in *)
      finish ~label:(sprintf "g%d cancelGame" game_no) Canceled;
      raise Game_canceled)
  in
  let update_mission i ~f =
    game := { !game with missions = set_nth !game.missions i ~f }
  in
  let update_proposal i j ~f =
    update_mission i ~f:(fun m -> { m with proposals = set_nth m.proposals j ~f })
  in
  let approve_bias =
    List.random_element_exn [ 0.15; 0.35; 0.5; 0.65; 0.85; 1. ] ~random_state:rs
  in
  let fail_bias = List.random_element_exn [ 0.; 0.3; 0.6; 0.9; 1. ] ~random_state:rs in
  let rec round mission_idx =
    let mission = List.nth_exn !game.missions mission_idx in
    let proposal_idx = List.length mission.proposals - 1 in
    let proposer = (List.last_exn mission.proposals).proposer in
    let at = sprintf "g%d m%d p%d" game_no mission_idx proposal_idx in
    (* proposeTeam *)
    let team = List.take (shuffle rs players) mission.team_size in
    update_proposal mission_idx proposal_idx ~f:(fun p -> { p with team });
    game := { !game with phase = Proposal_vote };
    write ~label:(at ^ " proposeTeam") ~events:[ Team_proposed proposer ];
    (* voteTeam: each voter is recorded publicly as they vote; once everyone has, one more
       write resolves the proposal *)
    let ballots =
      let bias = if proposal_idx = 4 then Float.max approve_bias 0.8 else approve_bias in
      List.map (shuffle rs players) ~f:(fun voter -> voter, chance rs bias)
    in
    List.iter ballots ~f:(fun (voter, _) ->
      update_proposal mission_idx proposal_idx ~f:(fun p ->
        { p with votes = p.votes @ [ voter ] });
      write ~label:(at ^ " voteTeam " ^ voter) ~events:[]);
    let approvers = List.filter_map ballots ~f:(fun (p, yes) -> Option.some_if yes p) in
    let approved = List.length approvers >= (n / 2) + 1 in
    update_proposal mission_idx proposal_idx ~f:(fun p ->
      { p with votes = approvers; state = (if approved then Approved else Rejected) });
    if not approved
    then
      if proposal_idx = 4
      then finish ~label:(at ^ " fifth rejection") Evil_win
      else (
        game := { !game with phase = Team_proposal };
        update_mission mission_idx ~f:(fun m ->
          { m with proposals = m.proposals @ [ next_proposal players ~after:proposer ] });
        write ~label:(at ^ " rejected") ~events:[ Proposal_rejected proposer ];
        round mission_idx)
    else (
      game := { !game with phase = Mission_vote };
      write ~label:(at ^ " approved") ~events:[ Proposal_approved proposer ];
      (* doMission: likewise, one write per card played and one to resolve the mission *)
      let cards =
        List.map (shuffle rs team) ~f:(fun player ->
          let fails = List.mem evil player ~equal:String.equal && chance rs fail_bias in
          player, fails)
      in
      List.iter cards ~f:(fun (player, _) ->
        update_mission mission_idx ~f:(fun m -> { m with team = m.team @ [ player ] });
        write ~label:(at ^ " doMission " ^ player) ~events:[]);
      let num_fails = List.count cards ~f:snd in
      update_mission mission_idx ~f:(fun m ->
        { m with
          team
        ; num_fails
        ; state = (if num_fails < m.fails_required then Success else Fail)
        });
      let count state =
        List.count !game.missions ~f:(fun m -> equal_mission_state m.state state)
      in
      if count Fail = 3
      then finish ~label:(at ^ " third failure") Evil_win
      else if count Success = 3
      then
        if with_merlin
        then (
          game := { !game with phase = Assassination };
          write ~label:(at ^ " third success") ~events:[ Mission_result ];
          finish
            ~label:(sprintf "g%d assassinate" game_no)
            (if Random.State.bool rs then Evil_win else Good_win))
        else finish ~label:(at ^ " third success") Good_win
      else (
        game := { !game with phase = Team_proposal };
        update_mission (mission_idx + 1) ~f:(fun m ->
          { m with proposals = [ next_proposal players ~after:proposer ] });
        write ~label:(at ^ " mission done") ~events:[ Mission_result ];
        round (mission_idx + 1)))
  in
  try
    write ~label:(sprintf "g%d startGame" game_no) ~events:[ Game_started ];
    round 0
  with
  | Game_canceled -> ()
;;

let lobby_writes ~seed : write list =
  let rs = Random.State.make [| seed |] in
  let roster = List.take names (5 + Random.State.int rs 6) in
  let admin : admin = { uid = "uid-ALICE"; name = "ALICE" } in
  let users =
    List.map roster ~f:(fun name : (string * lobby_user) ->
      name, { name; uid = Some ("uid-" ^ name) })
  in
  let writes = Queue.create () in
  let emit ~game_no ~label ~events game =
    Queue.enqueue
      writes
      { label; game_no; events; data = { name = ""; admin; users; game } }
  in
  (* createLobby writes [game: { state: 'INIT' }] and nothing else about a game *)
  emit
    ~game_no:0
    ~label:"createLobby"
    ~events:[]
    { state = Init
    ; phase = Unknown_phase ""
    ; players = []
    ; roles = []
    ; missions = []
    ; outcome = None
    ; in_game_log = false
    ; time_created = None
    };
  for game_no = 1 to 2 + Random.State.int rs 3 do
    play_game rs ~game_no ~roster ~emit:(emit ~game_no)
  done;
  Queue.to_list writes
;;
