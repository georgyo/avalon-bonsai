open! Core
open Avalon_core
open Types

let show (events : Transition.event list) : string =
  String.concat
    ~sep:" "
    (List.map events ~f:(fun e -> Sexp.to_string [%sexp (e : Transition.event)]))
;;

let lobby ?(admin = "ALICE") ?(users = Fixtures.players) (game : game_data) : lobby_data =
  { admin = { uid = "uid-" ^ admin; name = admin }
  ; users =
      List.map users ~f:(fun name : (string * lobby_user) ->
        name, { name; uid = Some ("uid-" ^ name) })
  ; game
  }
;;

(* the events for a lobby whose game goes from [old] to [new_] and nothing else changes *)
let detect ~(old : game_data) ~(new_ : game_data) : string =
  show (Transition.detect ~old:(lobby old) ~new_:(lobby new_))
;;

(* ---- the lobby document as the server writes it through one 5-player game ---- *)

let with_mission (game : game_data) idx (mission : mission) : game_data =
  { game with
    missions = List.mapi game.missions ~f:(fun i m -> if i = idx then mission else m)
  }
;;

let mission_0 ~proposals =
  Fixtures.make_mission ~state:M_pending ~size:2 ~team:[] ~proposals ()
;;

let team = [ "ALICE"; "BOB" ]

(* [game.timeCreated] of the [n]th game played in the lobby *)
let game_no n (game : game_data) : game_data =
  { game with time_created = Some (sprintf "%d.000000000" (1_700_000_000 + (600 * n))) }
;;

let unstamped (game : game_data) : game_data = { game with time_created = None }

(* startGame: mission 1, ALICE to propose *)
let started = game_no 1 Fixtures.mid_game

(* proposeTeam *)
let proposed =
  with_mission
    { started with phase = Proposal_vote }
    0
    (mission_0 ~proposals:[ { (Fixtures.pending "ALICE") with team } ])
;;

(* the vote fails: BOB to propose *)
let rejected =
  with_mission
    started
    0
    (mission_0 ~proposals:[ Fixtures.rejected "ALICE" team; Fixtures.pending "BOB" ])
;;

(* the vote passes: the team is on the mission *)
let approved =
  with_mission
    { started with phase = Mission_vote }
    0
    (mission_0 ~proposals:[ Fixtures.approved "ALICE" team ])
;;

(* the mission is over: mission 2, BOB to propose *)
let mission_done =
  let game = with_mission started 0 (Fixtures.success ~size:2 ~team ~proposer:"ALICE") in
  with_mission
    game
    1
    { (Fixtures.pending_mission ~size:3) with proposals = [ Fixtures.pending "BOB" ] }
;;

(* BOB has proposed a team for mission 2 *)
let next_proposed =
  with_mission
    { mission_done with phase = Proposal_vote }
    1
    { (Fixtures.pending_mission ~size:3) with
      proposals = [ { (Fixtures.pending "BOB") with team = [ "BOB"; "CARL"; "DAVE" ] } ]
    }
;;

(* the third mission succeeded: the assassin picks a target *)
let assassination = game_no 1 { Fixtures.good_win with state = Active; outcome = None }
let ended = game_no 1 Fixtures.good_win

let canceled (game : game_data) : game_data =
  { game with
    state = Game_ended
  ; outcome =
      Some
        { state = Canceled
        ; message = "Canceled by ALICE"
        ; assassinated = None
        ; roles = Fixtures.roles_assignment
        ; votes = []
        }
  }
;;

let init : game_data =
  { state = Init
  ; phase = Unknown_phase ""
  ; players = []
  ; roles = []
  ; missions = []
  ; outcome = None
  ; in_game_log = false
  ; time_created = None
  }
;;

(* ---- one write after another: what a connected client sees ---- *)

let%test_unit "identical snapshots are no event" =
  List.iter [ init; started; proposed; approved; assassination; ended ] ~f:(fun game ->
    [%test_result: string] (detect ~old:game ~new_:game) ~expect:"")
;;

let%test_unit "a recorded vote or mission card is no event" =
  let voted =
    with_mission
      proposed
      0
      (mission_0
         ~proposals:[ { (Fixtures.pending "ALICE") with team; votes = [ "CARL" ] } ])
  in
  let played =
    with_mission approved 0 { (List.hd_exn approved.missions) with team = [ "BOB" ] }
  in
  [%test_result: string] (detect ~old:proposed ~new_:voted) ~expect:"";
  [%test_result: string] (detect ~old:approved ~new_:played) ~expect:""
;;

let%test_unit "a proposed team names its proposer" =
  [%test_result: string]
    (detect ~old:started ~new_:proposed)
    ~expect:"(Team_proposed ALICE)"
;;

let%test_unit "an approved team names its proposer" =
  [%test_result: string]
    (detect ~old:proposed ~new_:approved)
    ~expect:"(Proposal_approved ALICE)"
;;

let%test_unit "a rejected team names the proposer who lost the vote, not the next one" =
  [%test_result: string]
    (detect ~old:proposed ~new_:rejected)
    ~expect:"(Proposal_rejected ALICE)"
;;

let%test_unit "a finished mission is a mission result, not a rejection" =
  [%test_result: string]
    (detect ~old:approved ~new_:mission_done)
    ~expect:"Mission_result"
;;

let%test_unit "the mission that leads to the assassination is a mission result" =
  let last_mission =
    with_mission
      { assassination with phase = Mission_vote }
      2
      (Fixtures.make_mission
         ~state:M_pending
         ~size:2
         ~team:[]
         ~proposals:[ Fixtures.approved "CARL" team ]
         ())
  in
  [%test_result: string]
    (detect ~old:last_mission ~new_:assassination)
    ~expect:"Mission_result"
;;

let%test_unit "an unknown phase is no event" =
  [%test_result: string]
    (detect ~old:proposed ~new_:{ proposed with phase = Unknown_phase "LUNCH" })
    ~expect:""
;;

let%test_unit "a game starts from a fresh lobby and after an earlier game" =
  [%test_result: string] (detect ~old:init ~new_:started) ~expect:"Game_started";
  [%test_result: string]
    (detect ~old:ended ~new_:(game_no 2 started))
    ~expect:"Game_started";
  [%test_result: string]
    (detect ~old:(canceled proposed) ~new_:(game_no 2 started))
    ~expect:"Game_started"
;;

let%test_unit "a game that ends is only that, whatever else the write changed" =
  (* the assassination, a cancel, and a mission or fifth rejection that decides the game *)
  [%test_result: string] (detect ~old:assassination ~new_:ended) ~expect:"Game_ended";
  [%test_result: string]
    (detect ~old:proposed ~new_:(canceled proposed))
    ~expect:"Game_ended";
  [%test_result: string]
    (detect
       ~old:{ ended with state = Active; phase = Mission_vote; outcome = None }
       ~new_:ended)
    ~expect:"Game_ended"
;;

let%test_unit "admin, roster and game changes come out in that order" =
  let old = lobby proposed in
  let new_ =
    lobby approved ~admin:"BOB" ~users:[ "BOB"; "CARL"; "DAVE"; "EVE"; "FRAN" ]
  in
  [%test_result: string]
    (show (Transition.detect ~old ~new_))
    ~expect:"(New_admin((uid uid-BOB)(name BOB))) Users_changed (Proposal_approved ALICE)"
;;

let%test_unit "the roster changed when anyone joined, left, or was swapped for another" =
  let roster users =
    show (Transition.detect ~old:(lobby init) ~new_:(lobby init ~users))
  in
  [%test_result: string] (roster (Fixtures.players @ [ "FRAN" ])) ~expect:"Users_changed";
  [%test_result: string]
    (roster [ "ALICE"; "BOB"; "CARL"; "DAVE" ])
    ~expect:"Users_changed";
  [%test_result: string]
    (roster [ "ALICE"; "BOB"; "CARL"; "DAVE"; "FRAN" ])
    ~expect:"Users_changed";
  (* the same people in another key order is not a change *)
  [%test_result: string] (roster (List.rev Fixtures.players)) ~expect:""
;;

let%test_unit "every write of a simulated lobby yields exactly its event" =
  List.iter (List.range 1 21) ~f:(fun seed ->
    let writes = Lobby_sim.lobby_writes ~seed in
    List.iter2_exn
      (List.drop_last_exn writes)
      (List.tl_exn writes)
      ~f:(fun (old : Lobby_sim.write) (new_ : Lobby_sim.write) ->
        [%test_result: string]
          (show (Transition.detect ~old:old.data ~new_:new_.data))
          ~expect:(show new_.events)
          ~message:(sprintf "seed %d: %s, then %s" seed old.label new_.label)))
;;

(* ---- writes missed in between: what a client sees that was away ---- *)

(* A cancel and restart leaves the lobby ACTIVE and a start and cancel leaves it ENDED, so
   it takes the game's own identity to see that it was replaced. *)

let%test_unit "cancel and restart seen as one step is a game start" =
  let restarted = game_no 2 started in
  [%test_result: string] (detect ~old:proposed ~new_:restarted) ~expect:"Game_started";
  [%test_result: string] (detect ~old:approved ~new_:restarted) ~expect:"Game_started";
  [%test_result: string]
    (detect ~old:assassination ~new_:restarted)
    ~expect:"Game_started";
  (* however far the new game has got: at the very point the old one was left at, where
     not one other field differs, or in a phase whose own event must not be reported *)
  [%test_result: string]
    (detect ~old:proposed ~new_:(game_no 2 proposed))
    ~expect:"Game_started";
  [%test_result: string]
    (detect ~old:started ~new_:(game_no 2 approved))
    ~expect:"Game_started"
;;

let%test_unit "start and cancel seen as one step is a game end" =
  [%test_result: string]
    (detect ~old:ended ~new_:(game_no 2 (canceled started)))
    ~expect:"Game_ended";
  [%test_result: string]
    (detect ~old:ended ~new_:(game_no 2 (canceled proposed)))
    ~expect:"Game_ended";
  [%test_result: string]
    (detect ~old:(canceled proposed) ~new_:(game_no 2 (canceled proposed)))
    ~expect:"Game_ended"
;;

let%test_unit "a whole game missed, into the next or out of the last, is one event" =
  [%test_result: string]
    (detect ~old:proposed ~new_:(game_no 3 (canceled approved)))
    ~expect:"Game_ended";
  [%test_result: string]
    (detect ~old:ended ~new_:(game_no 3 next_proposed))
    ~expect:"Game_started"
;;

let%test_unit "an ended game seen again is not another game end" =
  let old = lobby ended in
  let new_ = lobby ended ~users:(Fixtures.players @ [ "FRAN" ]) in
  [%test_result: string] (show (Transition.detect ~old ~new_)) ~expect:"Users_changed"
;;

(* A false "Game Started" in the middle of a game would be worse than a missed one, so a
   game counts as replaced only when both stamps are there to say so. *)
let%test_unit "without both stamps the snapshots are compared as one game" =
  [%test_result: string] (detect ~old:(unstamped proposed) ~new_:proposed) ~expect:"";
  [%test_result: string] (detect ~old:proposed ~new_:(unstamped proposed)) ~expect:"";
  [%test_result: string]
    (detect ~old:(unstamped ended) ~new_:(game_no 2 (canceled proposed)))
    ~expect:"";
  [%test_result: string]
    (detect ~old:(unstamped proposed) ~new_:(unstamped approved))
    ~expect:"(Proposal_approved ALICE)";
  [%test_result: string]
    (detect ~old:(unstamped ended) ~new_:(unstamped started))
    ~expect:"Game_started"
;;

let%test_unit "a phase is reported only for an active game" =
  (* two unstamped ended games in different phases: not a mission result, not a proposal *)
  [%test_result: string]
    (detect ~old:(unstamped ended) ~new_:(unstamped (canceled started)))
    ~expect:"";
  [%test_result: string]
    (detect ~old:(unstamped ended) ~new_:(unstamped (canceled proposed)))
    ~expect:""
;;

let finished_missions (game : game_data) =
  List.count game.missions ~f:(fun m -> not (equal_mission_state m.state M_pending))
;;

let%test_unit "whichever writes were missed: a new game, its end, a mission result" =
  List.iter (List.range 1 21) ~f:(fun seed ->
    let writes = Array.of_list (Lobby_sim.lobby_writes ~seed) in
    Array.iteri writes ~f:(fun i (old : Lobby_sim.write) ->
      for j = i + 1 to Array.length writes - 1 do
        let new_ = writes.(j) in
        let events = Transition.detect ~old:old.data ~new_:new_.data in
        (* the client was already in this game, in this state *)
        let was state =
          old.game_no = new_.game_no && equal_game_state old.data.game.state state
        in
        let ok =
          match new_.data.game.state with
          | Active when not (was Active) ->
            [%equal: Transition.event list] events [ Game_started ]
          | Game_ended when not (was Game_ended) ->
            [%equal: Transition.event list] events [ Game_ended ]
          | Game_ended | Init -> List.is_empty events
          | Active ->
            (* the same game, still going: a mission result exactly when a mission was
               finished in between, and never a start or an end *)
            let has event = List.mem events event ~equal:Transition.equal_event in
            Bool.equal
              (has Mission_result)
              (finished_missions new_.data.game > finished_missions old.data.game)
            && (not (has Game_started))
            && not (has Game_ended)
        in
        if not ok
        then
          failwithf "seed %d: %s, then %s: %s" seed old.label new_.label (show events) ()
      done))
;;

(* The roles and seating a client holds for the next game, taken over from the lobby's
   latest game as [State] does: on its first sight of the lobby, and then on the events
   that [Transition.adopts_game]. *)
let adopt (game : game_data) (roles, seating) =
  ( (if List.is_empty game.roles then roles else game.roles)
  , Transition.seat_like ~last:game.players seating )
;;

let%test_unit "whichever writes were missed, the lobby is configured like its last game" =
  List.iter (List.range 1 21) ~f:(fun seed ->
    let writes = Array.of_list (Lobby_sim.lobby_writes ~seed) in
    Array.iteri writes ~f:(fun i (old : Lobby_sim.write) ->
      let seen = adopt old.data.game ([], List.map old.data.users ~f:fst) in
      for j = i + 1 to Array.length writes - 1 do
        let new_ = writes.(j) in
        let configuration =
          List.fold
            (Transition.detect ~old:old.data ~new_:new_.data)
            ~init:seen
            ~f:(fun configuration event ->
              if Transition.adopts_game event
              then adopt new_.data.game configuration
              else configuration)
        in
        (* every game is played with the whole roster, so its seating is all of it *)
        if new_.game_no > 0
        then
          [%test_result: string list * string list]
            configuration
            ~expect:(new_.data.game.roles, new_.data.game.players)
            ~message:(sprintf "seed %d: %s, then %s" seed old.label new_.label)
      done))
;;

let%test_unit "a game end is the first sight of a game whose start was missed" =
  (* game 1 seen active, ended or canceled, or no game seen yet; then game 2 seen only
     once it was canceled *)
  List.iter
    [ proposed; ended; canceled proposed; init ]
    ~f:(fun old ->
      let events =
        Transition.detect ~old:(lobby old) ~new_:(lobby (game_no 2 (canceled started)))
      in
      [%test_result: bool] (List.exists events ~f:Transition.adopts_game) ~expect:true)
;;

(* A player has to vote on every proposal, so the stretch they can be away for is the
   mission itself — and they come back when the next leader has already proposed. *)

let%test_unit "waking after the next leader has proposed still shows the mission result" =
  [%test_result: string]
    (detect ~old:proposed ~new_:next_proposed)
    ~expect:"Mission_result";
  [%test_result: string]
    (detect ~old:approved ~new_:next_proposed)
    ~expect:"Mission_result (Team_proposed BOB)"
;;

let%test_unit "a mission result comes with whatever the game has moved on to since" =
  (* the next leader's team was already voted down *)
  let next_rejected =
    with_mission
      mission_done
      1
      { (Fixtures.pending_mission ~size:3) with
        proposals =
          [ Fixtures.rejected "BOB" [ "BOB"; "CARL"; "DAVE" ]; Fixtures.pending "CARL" ]
      }
  in
  [%test_result: string]
    (detect ~old:proposed ~new_:next_rejected)
    ~expect:"Mission_result (Proposal_rejected BOB)";
  (* a team is already on the next mission *)
  let next_approved =
    with_mission
      { mission_done with phase = Mission_vote }
      1
      { (Fixtures.pending_mission ~size:3) with
        proposals = [ Fixtures.approved "BOB" [ "BOB"; "CARL"; "DAVE" ] ]
      }
  in
  [%test_result: string]
    (detect ~old:approved ~new_:next_approved)
    ~expect:"Mission_result";
  (* several missions on: one result (the dialog shows the latest mission) *)
  [%test_result: string]
    (detect ~old:proposed ~new_:assassination)
    ~expect:"Mission_result"
;;

let%test_unit "a mission card played is not a mission result" =
  (* [mission.team] fills up as the cards come in; only its state says it is over *)
  let playing =
    with_mission
      approved
      0
      { (List.hd_exn approved.missions) with team = [ "ALICE"; "BOB" ] }
  in
  [%test_result: string] (detect ~old:approved ~new_:playing) ~expect:"";
  [%test_result: string]
    (detect ~old:proposed ~new_:playing)
    ~expect:"(Proposal_approved ALICE)"
;;

let%test_unit "a new game that cannot be told apart is at least not a mission result" =
  (* no stamps, so this restart is missed; but the first proposal of a game with no
     finished mission used to be taken for a mission result, with nothing to show *)
  [%test_result: string]
    (detect ~old:(unstamped proposed) ~new_:(unstamped started))
    ~expect:"";
  [%test_result: string]
    (detect ~old:(unstamped assassination) ~new_:(unstamped started))
    ~expect:""
;;

(* ---- the seating list ---- *)

let show_merge (list, changes) =
  sprintf
    "%s | %s"
    (String.concat ~sep:" " list)
    (String.concat
       ~sep:" "
       (List.map changes ~f:(fun c ->
          Sexp.to_string [%sexp (c : Transition.roster_change)])))
;;

let%test_unit "merge keeps the arranged order, drops leavers and appends joiners" =
  [%test_result: string]
    (show_merge
       (Transition.merge_player_list
          ~current:[ "C"; "A"; "B" ]
          ~users:[ "A"; "D"; "C"; "E" ]))
    ~expect:"C A D E | (Left B) (Joined D) (Joined E)"
;;

let%test_unit "merge with an unchanged roster keeps the list and reports nothing" =
  [%test_result: string]
    (show_merge
       (Transition.merge_player_list ~current:[ "C"; "A"; "B" ] ~users:[ "A"; "B"; "C" ]))
    ~expect:"C A B | "
;;

let%test_unit "the first roster is adopted as it is, with nobody reported as joining" =
  [%test_result: string]
    (show_merge (Transition.merge_player_list ~current:[] ~users:[ "B"; "A" ]))
    ~expect:"B A | "
;;

let seat ~last current = String.concat ~sep:" " (Transition.seat_like ~last current)

let%test_unit "the list is seated like the last game" =
  [%test_result: string]
    (seat ~last:[ "E"; "D"; "C"; "B"; "A" ] [ "A"; "B"; "C"; "D"; "E" ])
    ~expect:"E D C B A"
;;

let%test_unit "leavers of the last game are skipped and newcomers keep their order behind"
  =
  [%test_result: string]
    (seat ~last:[ "E"; "D"; "C"; "B"; "A" ] [ "G"; "A"; "B"; "F"; "D"; "E" ])
    ~expect:"E D B A G F"
;;

let%test_unit "without a last game the list stays as it is" =
  [%test_result: string] (seat ~last:[] [ "C"; "A"; "B" ]) ~expect:"C A B";
  [%test_result: string] (seat ~last:[ "X"; "Y" ] [ "C"; "A"; "B" ]) ~expect:"C A B";
  [%test_result: string] (seat ~last:[ "B"; "A" ] []) ~expect:""
;;

let%test_unit "a seating that names a player twice still seats everybody once" =
  (* the server only checks the length and that every name is in the lobby *)
  [%test_result: string]
    (seat ~last:[ "B"; "A"; "B"; "C"; "A" ] [ "A"; "B"; "C"; "D"; "E" ])
    ~expect:"B A C D E"
;;

let%test_unit "seating is always a permutation of the list" =
  let rs = Random.State.make [| 221 |] in
  let names = [ "A"; "B"; "C"; "D"; "E"; "F"; "G" ] in
  let some_of l =
    List.filter (List.permute l ~random_state:rs) ~f:(fun _ -> Random.State.bool rs)
  in
  for _ = 1 to 500 do
    let current = some_of names in
    let last = some_of names @ some_of names in
    [%test_result: string list]
      (List.sort (Transition.seat_like ~last current) ~compare:String.compare)
      ~expect:(List.sort current ~compare:String.compare)
  done
;;
