open! Core
open Avalon_core
open Types
module Model = State.Model

type t =
  { name : string
  ; description : string
  ; model : Model.t
  }

(* ---- people ---- *)

let lobby_code = "XKQ"
let uid name = "uid-" ^ String.lowercase name

let my_stats =
  { games = 42; good = 27; wins = 23; good_wins = 16; playtime_seconds = 61_200. }
;;

let global_stats =
  { games = 9_120
  ; good = 5_700
  ; wins = 4_610
  ; good_wins = 3_830
  ; playtime_seconds = 16_400_000.
  }
;;

(* ---- before the lobby ---- *)

let initial = State.For_testing.initial
let signed_out = { initial with auth_initialized = true }

let signed_in (user : user_data) =
  { signed_out with user = Some user; global_stats = Some global_stats }
;;

let returning_user =
  { uid = uid "ALICE"
  ; name = "ALICE"
  ; email = Some "alice@example.com"
  ; lobby = None
  ; stats = Some my_stats
  }
;;

(* what /login creates for a first-time anonymous user: no name, email or stats yet *)
let new_user = { uid = "uid-new"; name = ""; email = None; lobby = None; stats = None }

(* ---- in a lobby ---- *)

(* the lobby document's game before the first game starts: { state: "INIT" } *)
let no_game =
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

(* The model of [me] sitting in a lobby of [members] (in seating order), built the way
   [State.lobby_doc_updated] builds it from a lobby document. *)
let lobby
  ?(modal = Model.No_modal)
  ?(role_sheet = false)
  ?(in_game_log = false)
  ?time_created
  ?game
  ?(admin = "ALICE")
  ~me
  members
  : Model.t
  =
  let game_data =
    match game with
    | None -> no_game
    | Some sim -> { (Sim.game sim) with in_game_log; time_created }
  in
  let data : lobby_data =
    { admin = { uid = uid admin; name = admin }
    ; users =
        List.map members ~f:(fun name ->
          name, ({ name; uid = Some (uid name) } : lobby_user))
    ; game = game_data
    }
  in
  { initial with
    auth_initialized = true
  ; user =
      Some
        { uid = uid me
        ; name = me
        ; email = Some (String.lowercase me ^ "@example.com")
        ; lobby = Some lobby_code
        ; stats = Some my_stats
        }
  ; lobby =
      Some
        { name = lobby_code
        ; connected = true
        ; data = Some data
        ; role = Option.bind game ~f:(fun sim -> Sim.role_doc sim me)
        ; game = Some (Game.create game_data)
        }
  ; global_stats = Some global_stats
  ; player_list = members
  ; selected_roles =
      (* once a game has run, the role selection follows that game's roles *)
      (if List.is_empty game_data.roles
       then initial.selected_roles
       else String.Set.of_list game_data.roles)
  ; modal
  ; show_role_sheet = role_sheet
  }
;;

let five = [ "ALICE"; "BOB"; "CARL"; "DAVE"; "EVE" ]
let ten = five @ [ "FRANK"; "GRACE"; "HEIDI"; "IVAN"; "JUDY" ]

(* names at the server's limit: 20 characters, capital letters only *)
let long_names =
  [ "ALICE"
  ; "MAXIMILIANALEXANDRIA"
  ; "WWWWWWWWWWWWWWWWWWWW"
  ; "BARTHOLOMEWTHEBOLDER"
  ; "EVE"
  ]
;;

(* ---- a five-player game, step by step ---- *)

(* Two evil players. DAVE is the assassin: with Merlin in the game it is the evil player
   whose role has the highest assassination priority, and Evil Minion outranks Morgana. *)
module Five = struct
  let propose_and_vote t team ~approve = Sim.vote (Sim.propose t team) ~approve

  let run_mission ?(approve = five) t team ~fails =
    Sim.mission (propose_and_vote t team ~approve) ~fails
  ;;

  let started =
    Sim.start
      ~first_proposer:"ALICE"
      [ "ALICE", "MERLIN"
      ; "BOB", "MORGANA"
      ; "CARL", "PERCIVAL"
      ; "DAVE", "EVIL MINION"
      ; "EVE", "LOYAL FOLLOWER"
      ]
  ;;

  (* mission 1: ALICE proposes herself and BOB *)
  let voting = Sim.propose started [ "ALICE"; "BOB" ]
  let voting_some_cast = Sim.votes_so_far voting [ "ALICE"; "CARL"; "DAVE" ]
  let on_mission = Sim.vote voting ~approve:[ "ALICE"; "BOB"; "CARL"; "EVE" ]
  let on_mission_one_played = Sim.cards_so_far on_mission [ "ALICE" ]

  (* mission 1 succeeds; BOB leads mission 2 (a team of three) *)
  let mission_1_done = Sim.mission on_mission ~fails:[]

  (* BOB's team is voted down, so CARL proposes next *)
  let rejected_once =
    propose_and_vote mission_1_done [ "BOB"; "DAVE"; "EVE" ] ~approve:[ "BOB"; "DAVE" ]
  ;;

  (* CARL's team goes and BOB fails it: one mission each; DAVE leads mission 3 *)
  let mission_2_done =
    run_mission rejected_once [ "ALICE"; "BOB"; "CARL" ] ~fails:[ "BOB" ]
  ;;

  (* four rejected teams in a row: CARL's fifth proposal is the last chance ("hammer") *)
  let hammer =
    List.fold
      [ [ "DAVE"; "BOB" ]; [ "EVE"; "ALICE" ]; [ "ALICE"; "CARL" ]; [ "BOB"; "DAVE" ] ]
      ~init:mission_2_done
      ~f:(fun t team -> propose_and_vote t team ~approve:team)
  ;;

  let five_rejections =
    propose_and_vote hammer [ "CARL"; "EVE" ] ~approve:[ "CARL"; "EVE" ]
  ;;

  (* the good path: missions 3 and 4 succeed, so the assassin gets a shot at Merlin *)
  let mission_3_done = run_mission mission_2_done [ "DAVE"; "ALICE" ] ~fails:[]
  let assassination = run_mission mission_3_done [ "EVE"; "ALICE"; "CARL" ] ~fails:[]
  let merlin_assassinated = Sim.assassinate assassination "ALICE"
  let merlin_survived = Sim.assassinate assassination "CARL"

  (* the evil path: missions 3 and 4 fail *)
  let three_fails =
    let t = run_mission mission_2_done [ "DAVE"; "ALICE" ] ~fails:[ "DAVE" ] in
    run_mission
      t
      [ "EVE"; "BOB"; "DAVE" ]
      ~approve:[ "BOB"; "DAVE"; "EVE" ]
      ~fails:[ "BOB"; "DAVE" ]
  ;;

  let canceled = Sim.cancel mission_3_done ~by:"ALICE"
end

(* ---- a ten-player game ---- *)

(* Four evil players, and mission 4 needs two fail cards. *)
module Ten = struct
  let run_mission t team ~fails =
    Sim.mission (Sim.vote (Sim.propose t team) ~approve:ten) ~fails
  ;;

  let started =
    Sim.start
      ~first_proposer:"JUDY"
      [ "ALICE", "MERLIN"
      ; "BOB", "MORGANA"
      ; "CARL", "PERCIVAL"
      ; "DAVE", "ASSASSIN"
      ; "EVE", "LOYAL FOLLOWER"
      ; "FRANK", "MORDRED"
      ; "GRACE", "LOYAL FOLLOWER"
      ; "HEIDI", "OBERON"
      ; "IVAN", "LOYAL FOLLOWER"
      ; "JUDY", "LOYAL FOLLOWER"
      ]
  ;;

  (* two successes and a fail, with one rejected team on the way; DAVE leads mission 4 *)
  let mission_4 =
    let t = run_mission started [ "JUDY"; "ALICE"; "CARL" ] ~fails:[] in
    let t = run_mission t [ "ALICE"; "BOB"; "EVE"; "GRACE" ] ~fails:[ "BOB" ] in
    let evil = [ "BOB"; "DAVE"; "FRANK"; "HEIDI" ] in
    let t = Sim.vote (Sim.propose t evil) ~approve:evil in
    run_mission t [ "CARL"; "ALICE"; "EVE"; "IVAN" ] ~fails:[]
  ;;

  (* a single fail card is not enough on mission 4, so good reaches the assassination; the
     assassin then picks the wrong target *)
  let good_win =
    let t =
      run_mission mission_4 [ "DAVE"; "ALICE"; "CARL"; "EVE"; "GRACE" ] ~fails:[ "DAVE" ]
    in
    Sim.assassinate t "CARL"
  ;;
end

(* ---- the scenes ---- *)

let scene name description model = { name; description; model }

let playing ?modal ?role_sheet ?in_game_log ?time_created me game =
  lobby five ~me ~game ?modal ?role_sheet ?in_game_log ?time_created
;;

let ended game = lobby five ~me:"ALICE" ~game ~modal:End_game

let all =
  [ scene "loading" "startup, before Firebase has reported the sign-in state" initial
  ; scene
      "loading-lobby"
      "signed in with a lobby pointer, waiting for the first lobby snapshot"
      { (signed_in { returning_user with lobby = Some lobby_code }) with
        lobby =
          Some
            { name = lobby_code
            ; connected = false
            ; data = None
            ; role = None
            ; game = None
            }
      }
  ; scene
      "connection-problem"
      "the persistent reload card shown after a terminal listener error"
      { (signed_in returning_user) with
        problems =
          Session.Problem.report
            Session.Problem.none
            { scope = Lobby
            ; message = "Lost connection to the lobby. Please reload."
            ; provisional = false
            }
      }
  ; scene "login" "signed out: the login card (email tab)" signed_out
  ; scene
      "login-link-error"
      "signed out after an email sign-in link was refused"
      { signed_out with
        confirming_email_error = Some "Firebase: Error (auth/invalid-action-code)."
      }
  ; scene
      "lobby-select"
      "a returning email user choosing a lobby, with personal and global stats"
      (signed_in returning_user)
  ; scene
      "lobby-select-new"
      "a first-time anonymous user choosing a lobby: no name, no stats"
      { (signed_in new_user) with global_stats = None }
  ; scene
      "lobby-select-display-name"
      "a first-time user whose sign-in carries a name the server would refuse (no user \
       document yet, so the name comes from the Firebase display name)"
      { (signed_in { new_user with name = "John Smith" }) with global_stats = None }
  ; scene
      "lobby-select-link-ignored"
      "a guest who opened another account's email sign-in link, which their session left \
       unused"
      { (signed_in new_user) with ignored_email_link = Some "zoe@example.com" }
  ; scene
      "lobby-admin-1"
      "the admin alone in a new lobby, with the code to share"
      (lobby [ "ALICE" ] ~me:"ALICE")
  ; scene
      "lobby-admin-5"
      "the admin of a five-player lobby, ready to start"
      (lobby five ~me:"ALICE")
  ; scene "lobby-admin-10" "the admin of a full ten-player lobby" (lobby ten ~me:"ALICE")
  ; scene
      "lobby-admin-11"
      "the admin of a lobby with one player too many"
      (lobby (ten @ [ "KEVIN" ]) ~me:"ALICE")
  ; scene
      "lobby-admin-long-names"
      "the admin of a lobby whose players have 20-character names"
      (lobby long_names ~me:"ALICE")
  ; scene
      "lobby-member-long-name"
      "a player whose own name has 20 characters (the toolbar's name button)"
      (lobby long_names ~me:"WWWWWWWWWWWWWWWWWWWW")
  ; scene
      "lobby-member-5"
      "a non-admin in a five-player lobby, waiting for the admin"
      (lobby five ~me:"CARL")
  ; scene "lobby-member-10" "a non-admin in a ten-player lobby" (lobby ten ~me:"JUDY")
  ; scene
      "lobby-stats-sheet"
      "the bottom sheet opened from the toolbar before a game: personal stats"
      (lobby five ~me:"CARL" ~role_sheet:true)
  ; scene
      "lobby-spectator"
      "somebody who joined while a game was running and is not playing in it"
      (lobby (five @ [ "FRANK" ]) ~me:"FRANK" ~game:Five.voting)
  ; scene
      "game-start-dialog"
      "the Game Started dialog over the first team proposal"
      (playing "ALICE" Five.started ~modal:Start_game)
  ; scene
      "game-restarted"
      "a new game that replaced the last one within a single snapshot (canceled and \
       started again at once), so the board stayed up: the Game Started dialog"
      (playing
         "ALICE"
         Five.started
         ~modal:Start_game
         ~time_created:"2026-12-02T20:00:00Z")
  ; scene
      "game-role-merlin"
      "the role sheet of a good player who sees others (Merlin)"
      (playing "ALICE" Five.started ~role_sheet:true)
  ; scene
      "game-role-assassin"
      "the role sheet of the evil player who is also the assassin"
      (playing "DAVE" Five.started ~role_sheet:true)
  ; scene
      "game-role-assassin-role"
      "the role sheet of the player whose role is ASSASSIN"
      (lobby ten ~me:"DAVE" ~game:Ten.started ~role_sheet:true)
  ; scene
      "game-role-loyal"
      "the role sheet of a good player who sees nobody (Loyal Follower)"
      (playing "EVE" Five.started ~role_sheet:true)
  ; scene
      "game-proposal-proposer"
      "team proposal as the proposer: selectable players and the Propose Team button"
      (playing "ALICE" Five.started ~time_created:"2026-12-02T19:00:00Z")
  ; scene
      "game-proposal-other"
      "team proposal as somebody else, waiting for the proposer"
      (playing "EVE" Five.started)
  ; scene
      "game-proposal-after-rejection"
      "the second proposal of mission 2 as its proposer, showing how the last vote went"
      (playing "CARL" Five.rejected_once)
  ; scene
      "game-proposal-hammer"
      "the fifth and last proposal of a mission, as its proposer"
      (playing "CARL" Five.hammer)
  ; scene "game-vote" "voting on another player's team" (playing "CARL" Five.voting)
  ; scene
      "game-vote-own-team"
      "voting on the team you proposed yourself"
      (playing "ALICE" Five.voting)
  ; scene
      "game-vote-cast"
      "the proposal vote after you and two others have voted"
      (playing "CARL" Five.voting_some_cast)
  ; scene
      "game-mission-good"
      "on the mission team as a good player (Merlin)"
      (playing "ALICE" Five.on_mission)
  ; scene
      "game-mission-evil"
      "on the mission team as an evil player (Morgana)"
      (playing "BOB" Five.on_mission)
  ; scene
      "game-mission-waiting"
      "a mission in progress for somebody who is not on the team"
      (playing "EVE" Five.on_mission)
  ; scene
      "game-mission-played"
      "on the mission team after playing your card, waiting for the other member"
      (playing "ALICE" Five.on_mission_one_played)
  ; scene
      "game-mission-succeeded-dialog"
      "the Mission Succeeded dialog over the next team proposal"
      (playing "ALICE" Five.mission_1_done ~modal:Mission_result)
  ; scene
      "game-mission-failed-dialog"
      "the Mission Failed dialog over the next team proposal"
      (playing "ALICE" Five.mission_2_done ~modal:Mission_result)
  ; scene
      "game-log"
      "mission 3 with the in-game log on: one success, one fail and a rejected team so \
       far"
      (playing
         "ALICE"
         Five.mission_2_done
         ~in_game_log:true
         ~time_created:"2026-12-02T18:00:00Z")
  ; scene
      "game-assassination-assassin"
      "the assassination as the assassin: selectable targets and the Assassinate button"
      (playing "DAVE" Five.assassination)
  ; scene
      "game-assassination-other"
      "the assassination as anybody else, waiting for the assassin"
      (playing "ALICE" Five.assassination)
  ; scene
      "game-10-players"
      "a ten-player game at mission 4, which needs two fails, with the in-game log on"
      (lobby ten ~me:"DAVE" ~game:Ten.mission_4 ~in_game_log:true)
  ; scene
      "end-good-win"
      "the end-game dialog: good wins because the assassin picked the wrong player"
      (ended Five.merlin_survived)
  ; scene
      "end-good-win-10"
      "the end-game dialog of a ten-player game won by good"
      (lobby ten ~me:"ALICE" ~game:Ten.good_win ~modal:End_game)
  ; scene
      "end-evil-missions"
      "the end-game dialog: evil wins with three failed missions"
      (ended Five.three_fails)
  ; scene
      "end-evil-assassination"
      "the end-game dialog: evil wins by assassinating Merlin"
      (ended Five.merlin_assassinated)
  ; scene
      "end-evil-rejections"
      "the end-game dialog: evil wins after five rejected teams in a row"
      (ended Five.five_rejections)
  ; scene
      "end-canceled"
      "the end-game dialog of a game canceled part-way through"
      (ended Five.canceled)
  ]
;;

let () =
  match
    List.find_a_dup all ~compare:(Comparable.lift String.compare ~f:(fun s -> s.name))
  with
  | Some dup -> failwithf "Scenes: duplicate scene name %s" dup.name ()
  | None -> ()
;;

let find name = List.find all ~f:(fun s -> String.equal s.name name)
