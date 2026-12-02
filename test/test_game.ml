open! Core
open Avalon_core

let lines l = String.concat ~sep:"\n" l

let%test_unit "init game derives no current mission" =
  let g = Game.create { Fixtures.good_win with state = Init; outcome = None } in
  let actual =
    sprintf
      "num_players=%d mission_idx=%d proposal_idx=%d proposer=%s"
      g.num_players
      g.current_mission_idx
      g.current_proposal_idx
      (Option.value g.current_proposer ~default:"-")
  in
  [%test_result: string]
    actual
    ~expect:"num_players=0 mission_idx=-1 proposal_idx=-1 proposer=-"
;;

let%test_unit "mid game derives current proposer and hammer" =
  let g = Game.create Fixtures.mid_game in
  let actual =
    lines
      [ sprintf
          "num_players=%d mission_idx=%d proposal_idx=%d"
          g.num_players
          g.current_mission_idx
          g.current_proposal_idx
      ; sprintf
          "proposer=%s hammer=%s"
          (Option.value g.current_proposer ~default:"-")
          (Option.value g.hammer ~default:"-")
      ]
  in
  [%test_result: string]
    actual
    ~expect:
      (lines
         [ "num_players=5 mission_idx=0 proposal_idx=0"; "proposer=ALICE hammer=EVE" ])
;;

let last_proposer g =
  match Game.last_proposal g with
  | Some p -> p.proposer
  | None -> "-"
;;

let%test_unit "last_proposal: a re-proposal within a mission returns the prior proposal" =
  let m0 =
    Fixtures.make_mission
      ~state:M_pending
      ~size:2
      ~team:[]
      ~proposals:[ Fixtures.rejected "ALICE" [ "ALICE"; "BOB" ]; Fixtures.pending "BOB" ]
      ()
  in
  let g =
    Game.create
      { Fixtures.mid_game with missions = m0 :: List.tl_exn Fixtures.mid_game.missions }
  in
  [%test_result: string]
    (sprintf
       "idx=%d proposer=%s last=%s"
       g.current_proposal_idx
       (Option.value g.current_proposer ~default:"-")
       (last_proposer g))
    ~expect:"idx=1 proposer=BOB last=ALICE"
;;

let%test_unit "last_proposal: first proposal of mission 2 returns mission 1's approved \
               team"
  =
  let m0 = Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE" in
  let m1 =
    Fixtures.make_mission
      ~state:M_pending
      ~size:3
      ~team:[]
      ~proposals:[ Fixtures.pending "BOB" ]
      ()
  in
  let g =
    Game.create
      { Fixtures.mid_game with
        missions = m0 :: m1 :: List.drop Fixtures.mid_game.missions 2
      }
  in
  [%test_result: string]
    (sprintf "mission_idx=%d last=%s" g.current_mission_idx (last_proposer g))
    ~expect:"mission_idx=1 last=ALICE"
;;

let%test_unit "hammer index wraps around the player list" =
  (* EVE (seat 4) proposes the first proposal of mission 0: hammer = (4 + (4-0)) mod 5 = 3
     = DAVE *)
  let m0 =
    Fixtures.make_mission
      ~state:M_pending
      ~size:2
      ~team:[]
      ~proposals:[ Fixtures.pending "EVE" ]
      ()
  in
  let g =
    Game.create
      { Fixtures.mid_game with missions = m0 :: List.tl_exn Fixtures.mid_game.missions }
  in
  [%test_result: string]
    (sprintf
       "proposer=%s hammer=%s"
       (Option.value g.current_proposer ~default:"-")
       (Option.value g.hammer ~default:"-"))
    ~expect:"proposer=EVE hammer=DAVE"
;;

(* MISSION_VOTE situation: the current mission has NO Pending proposal (its last proposal
   was approved and the team is out voting). The current proposal must fall back to the
   last one, and the hammer is still derived from it. *)
let%test_unit "no pending proposal (MISSION_VOTE) falls back to the last proposal" =
  let m0 =
    Fixtures.make_mission
      ~state:M_pending
      ~size:2
      ~team:[ "ALICE"; "BOB" ]
      ~proposals:
        [ Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
        ; Fixtures.approved "BOB" [ "ALICE"; "BOB" ]
        ]
      ()
  in
  let g =
    Game.create
      { Fixtures.mid_game with
        phase = Mission_vote
      ; missions = m0 :: List.tl_exn Fixtures.mid_game.missions
      }
  in
  [%test_result: string]
    (sprintf
       "idx=%d proposer=%s hammer=%s"
       g.current_proposal_idx
       (Option.value g.current_proposer ~default:"-")
       (Option.value g.hammer ~default:"-"))
    ~expect:"idx=1 proposer=BOB hammer=EVE"
;;

let%test_unit "degenerate: empty player list yields no hammer and no crash" =
  let g = Game.create { Fixtures.mid_game with players = [] } in
  [%test_result: string]
    (sprintf
       "num_players=%d proposer=%s hammer=%s"
       g.num_players
       (Option.value g.current_proposer ~default:"-")
       (Option.value g.hammer ~default:"-"))
    ~expect:"num_players=0 proposer=ALICE hammer=-"
;;

let%test_unit "degenerate: proposer not in the player list yields no hammer and no crash" =
  let m0 =
    Fixtures.make_mission
      ~state:M_pending
      ~size:2
      ~team:[]
      ~proposals:[ Fixtures.pending "ZED" ]
      ()
  in
  let g =
    Game.create
      { Fixtures.mid_game with missions = m0 :: List.tl_exn Fixtures.mid_game.missions }
  in
  [%test_result: string]
    (sprintf
       "proposer=%s hammer=%s"
       (Option.value g.current_proposer ~default:"-")
       (Option.value g.hammer ~default:"-"))
    ~expect:"proposer=ZED hammer=-"
;;

let%test_unit "all missions resolved derives no current mission/proposer/hammer" =
  let s ~proposer team = Fixtures.success ~size:(List.length team) ~team ~proposer in
  let f proposer team = Fixtures.fail ~team ~proposer in
  let g =
    Game.create
      { Fixtures.good_win with
        state = Game_ended
      ; missions =
          [ s ~proposer:"ALICE" [ "ALICE"; "BOB" ]
          ; f "BOB" [ "ALICE"; "DAVE"; "EVE" ]
          ; s ~proposer:"CARL" [ "ALICE"; "BOB" ]
          ; f "DAVE" [ "DAVE"; "EVE"; "CARL" ]
          ; s ~proposer:"EVE" [ "ALICE"; "BOB" ]
          ]
      }
  in
  [%test_result: string]
    (sprintf
       "num_players=%d mission_idx=%d proposal_idx=%d proposer=%s hammer=%s last=%s"
       g.num_players
       g.current_mission_idx
       g.current_proposal_idx
       (Option.value g.current_proposer ~default:"-")
       (Option.value g.hammer ~default:"-")
       (last_proposer g))
    ~expect:"num_players=5 mission_idx=-1 proposal_idx=-1 proposer=- hammer=- last=-"
;;

(* ----- game shapes the server really writes ----- *)

let derived (g : Game.t) =
  sprintf
    "mission_idx=%d proposal_idx=%d proposer=%s hammer=%s last=%s"
    g.current_mission_idx
    g.current_proposal_idx
    (Option.value g.current_proposer ~default:"-")
    (Option.value g.hammer ~default:"-")
    (last_proposer g)
;;

(* ASSASSINATION phase: the current (first PENDING) mission has no proposals at all, so
   there is no current proposal, proposer or hammer, and the proposal index is -1. This
   must not raise: every player's board is derived from it while the assassin picks a
   target. The last proposal is the approved team of the mission before. *)
let%test_unit "assassination phase: pending mission without proposals" =
  let g = Game.create Fixtures.assassination_phase in
  [%test_result: string]
    (derived g)
    ~expect:"mission_idx=3 proposal_idx=-1 proposer=- hammer=- last=CARL";
  [%test_result: bool] (Option.is_none g.current_proposal) ~expect:true
;;

(* Game lost to five rejections: the stuck mission is still PENDING and none of its five
   proposals is, so the current proposal falls back to the fifth. EVE proposed it and, it
   being the hammer proposal, also holds the hammer. *)
let%test_unit "five rejected proposals: falls back to the fifth proposal" =
  let g = Game.create Fixtures.five_rejection_loss in
  [%test_result: string]
    (derived g)
    ~expect:"mission_idx=0 proposal_idx=4 proposer=EVE hammer=EVE last=DAVE"
;;

(* A 10-player table: the hammer is four seats on modulo the table size, not modulo 5.
   FRAN (seat 5) opening a mission puts the hammer on JUDY (seat 9); IVAN (seat 8) wraps
   around to CARL (seat 2). *)
let%test_unit "hammer on a 10-player table" =
  let opened_by proposer =
    let missions =
      Fixtures.make_mission
        ~state:M_pending
        ~size:3
        ~team:[]
        ~proposals:[ Fixtures.pending proposer ]
        ()
      :: List.map [ 4; 4; 5; 5 ] ~f:(fun size -> Fixtures.pending_mission ~size)
    in
    Game.create
      { Fixtures.ten_evil_win with
        state = Active
      ; phase = Team_proposal
      ; missions
      ; outcome = None
      }
  in
  [%test_result: string]
    (lines [ derived (opened_by "FRAN"); derived (opened_by "IVAN") ])
    ~expect:
      (lines
         [ "mission_idx=0 proposal_idx=0 proposer=FRAN hammer=JUDY last=-"
         ; "mission_idx=0 proposal_idx=0 proposer=IVAN hammer=CARL last=-"
         ])
;;

(* The server deals evil first; the Roles tab lists the catalogue order, as Vue does. *)
let%test_unit "role_infos: catalogue order, data untouched" =
  let server_order =
    [ "MORGANA"
    ; "EVIL MINION"
    ; "EVIL MINION"
    ; "MERLIN"
    ; "PERCIVAL"
    ; "LOYAL FOLLOWER"
    ; "NO SUCH ROLE"
    ; "LOYAL FOLLOWER"
    ]
  in
  let g = Game.create { Fixtures.mid_game with roles = server_order } in
  [%test_result: string list]
    (List.map (Game.role_infos g) ~f:(fun (r : Types.role) -> r.name))
    ~expect:
      [ "MERLIN"
      ; "PERCIVAL"
      ; "LOYAL FOLLOWER"
      ; "LOYAL FOLLOWER"
      ; "MORGANA"
      ; "EVIL MINION"
      ; "EVIL MINION"
      ];
  [%test_result: string list] (Game.roles g) ~expect:server_order
;;
