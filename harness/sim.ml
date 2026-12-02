open! Core
open Avalon_core
open Types

(* See the mli. The comments below name the server function each step mirrors. *)

type t =
  { game : game_data
  ; secret_roles : role_assignment list (* seating order *)
  ; mission_votes : bool String.Map.t list (* the server's secret [votes.mission] *)
  }

let game t = t.game
let mem = List.mem ~equal:String.equal
let role_exn name = Map.find_exn Avalonlib.role_map name

(* makeMissions *)
let mission_sizes = function
  | 5 -> [ 2; 3; 2; 3; 3 ]
  | 6 -> [ 2; 3; 4; 3; 4 ]
  | 7 -> [ 2; 3; 3; 4; 4 ]
  | 8 | 9 | 10 -> [ 3; 4; 4; 5; 5 ]
  | n -> failwithf "Sim.start: no game for %d players" n ()
;;

let new_proposal proposer = { proposer; team = []; votes = []; state = Pending }

(* proposalTemplate: the seat after the previous proposer leads next *)
let proposal_after t ~proposer =
  let players = t.game.players in
  match List.findi players ~f:(fun _ p -> String.equal p proposer) with
  | Some (i, _) -> new_proposal (List.nth_exn players ((i + 1) % List.length players))
  | None -> failwithf "Sim: proposer %s is not playing" proposer ()
;;

let start ?(in_game_log = false) ~first_proposer assignments =
  let players = List.map assignments ~f:fst in
  let num_evil =
    match Avalonlib.get_num_evil_for_game_size (List.length players) with
    | Some n -> n
    | None -> failwithf "Sim.start: no game for %d players" (List.length players) ()
  in
  let evil =
    List.filter assignments ~f:(fun (_, r) -> equal_team (role_exn r).team Evil)
  in
  if List.length evil <> num_evil
  then
    failwithf
      "Sim.start: %d evil roles for a table that needs %d"
      (List.length evil)
      num_evil
      ();
  if not (mem players first_proposer)
  then failwithf "Sim.start: first proposer %s is not playing" first_proposer ();
  (* assignRoles: with Merlin in the game, the evil player whose role has the highest
     assassination priority is the assassin *)
  let assassin =
    if List.exists assignments ~f:(fun (_, r) -> String.equal r "MERLIN")
    then
      List.max_elt evil ~compare:(fun (_, a) (_, b) ->
        Comparable.lift
          [%compare: int option]
          ~f:(fun r -> (role_exn r).assassination_priority)
          a
          b)
      |> Option.map ~f:fst
    else None
  in
  let secret_roles =
    List.map assignments ~f:(fun (name, role) ->
      { name; role; assassin = [%equal: string option] assassin (Some name) })
  in
  (* startGame writes the role names evil team first, each team in catalog order *)
  let roles =
    let of_team team =
      List.filter_map assignments ~f:(fun (_, r) ->
        Option.some_if (equal_team (role_exn r).team team) r)
      |> List.sort ~compare:(Comparable.lift Int.compare ~f:Avalonlib.role_index)
    in
    of_team Evil @ of_team Good
  in
  let num_players = List.length players in
  let missions =
    List.mapi (mission_sizes num_players) ~f:(fun i team_size ->
      { state = M_pending
      ; team = []
      ; team_size
      ; fails_required = (if i = 3 && num_players >= 7 then 2 else 1)
      ; num_fails = 0
      ; proposals = (if i = 0 then [ new_proposal first_proposer ] else [])
      })
  in
  { game =
      { state = Active
      ; phase = Team_proposal
      ; players
      ; roles
      ; missions
      ; outcome = None
      ; in_game_log
      ; time_created = None
      }
  ; secret_roles
  ; mission_votes = []
  }
;;

(* ---- the current mission and proposal ---- *)

let expect t ~step phase =
  if not (equal_game_state t.game.state Active && equal_phase t.game.phase phase)
  then
    failwithf
      !"Sim.%s: not possible in state %{sexp:game_state}, phase %{sexp:phase}"
      step
      t.game.state
      t.game.phase
      ()
;;

let current_mission_idx t =
  match
    List.findi t.game.missions ~f:(fun _ m -> equal_mission_state m.state M_pending)
  with
  | Some (i, _) -> i
  | None -> failwith "Sim: no pending mission"
;;

let current_mission t = List.nth_exn t.game.missions (current_mission_idx t)
let current_proposal t = List.last_exn (current_mission t).proposals

let map_mission t idx ~f =
  { t with
    game =
      { t.game with
        missions = List.mapi t.game.missions ~f:(fun i m -> if i = idx then f m else m)
      }
  }
;;

let map_current_mission t ~f = map_mission t (current_mission_idx t) ~f

let map_current_proposal t ~f =
  map_current_mission t ~f:(fun m ->
    let n = List.length m.proposals in
    { m with
      proposals = List.mapi m.proposals ~f:(fun i p -> if i = n - 1 then f p else p)
    })
;;

let with_phase t phase = { t with game = { t.game with phase } }

let check_names ~step ~among names =
  List.iter names ~f:(fun n ->
    if not (mem among n) then failwithf "Sim.%s: %s is not eligible" step n ())
;;

(* endGameTxn: the phase is left as it was; the outcome reveals roles and mission cards *)
let end_game ?assassinated t state message =
  { t with
    game =
      { t.game with
        state = Game_ended
      ; outcome =
          Some
            { state
            ; message
            ; assassinated
            ; roles =
                (* a Firestore map comes back ordered by key, i.e. by player name *)
                List.sort
                  t.secret_roles
                  ~compare:
                    (Comparable.lift String.compare ~f:(fun (r : role_assignment) ->
                       r.name))
            ; votes = t.mission_votes
            }
      }
  }
;;

(* ---- the steps ---- *)

(* proposeTeam *)
let propose t team =
  expect t ~step:"propose" Team_proposal;
  check_names ~step:"propose" ~among:t.game.players team;
  let size = (current_mission t).team_size in
  if List.length team <> size || List.contains_dup team ~compare:String.compare
  then failwithf "Sim.propose: mission needs a team of %d distinct players" size ();
  with_phase (map_current_proposal t ~f:(fun p -> { p with team })) Proposal_vote
;;

(* voteTeam, before the last vote: [votes] lists who has voted *)
let votes_so_far t voted =
  expect t ~step:"votes_so_far" Proposal_vote;
  check_names ~step:"votes_so_far" ~among:t.game.players voted;
  map_current_proposal t ~f:(fun p -> { p with votes = voted })
;;

(* voteTeam, the last vote: [votes] becomes the approvers *)
let vote t ~approve =
  expect t ~step:"vote" Proposal_vote;
  check_names ~step:"vote" ~among:t.game.players approve;
  let proposal = current_proposal t in
  let approved = List.length approve >= (List.length t.game.players / 2) + 1 in
  if approved
  then (
    let t =
      map_current_proposal t ~f:(fun p -> { p with votes = approve; state = Approved })
    in
    with_phase
      { t with mission_votes = t.mission_votes @ [ String.Map.empty ] }
      Mission_vote)
  else (
    let rejections = List.length (current_mission t).proposals in
    let t =
      map_current_proposal t ~f:(fun p -> { p with votes = approve; state = Rejected })
    in
    if rejections = 5
    then end_game t Evil_win "Five team proposals in a row rejected"
    else (
      let next = proposal_after t ~proposer:proposal.proposer in
      with_phase
        (map_current_mission t ~f:(fun m -> { m with proposals = m.proposals @ [ next ] }))
        Team_proposal))
;;

(* doMission, before the last card: the mission's [team] lists who has played *)
let cards_so_far t played =
  expect t ~step:"cards_so_far" Mission_vote;
  check_names ~step:"cards_so_far" ~among:(current_proposal t).team played;
  map_current_mission t ~f:(fun m -> { m with team = played })
;;

(* doMission, the last card *)
let mission t ~fails =
  expect t ~step:"mission" Mission_vote;
  let proposal = current_proposal t in
  check_names ~step:"mission" ~among:proposal.team fails;
  let idx = current_mission_idx t in
  let cards =
    String.Map.of_alist_exn (List.map proposal.team ~f:(fun n -> n, not (mem fails n)))
  in
  let t =
    map_mission t idx ~f:(fun m ->
      let num_fails = List.length fails in
      { m with
        team = proposal.team
      ; num_fails
      ; state = (if num_fails < m.fails_required then Success else Fail)
      })
  in
  let t =
    { t with
      mission_votes =
        List.mapi t.mission_votes ~f:(fun i v -> if i = idx then cards else v)
    }
  in
  let count state =
    List.count t.game.missions ~f:(fun m -> equal_mission_state m.state state)
  in
  if count Fail = 3
  then end_game t Evil_win "Three failed missions"
  else if count Success = 3
  then
    if mem t.game.roles "MERLIN"
    then with_phase t Assassination
    else end_game t Good_win "Three missions succeeded"
  else (
    let next = proposal_after t ~proposer:proposal.proposer in
    with_phase
      (map_mission t (idx + 1) ~f:(fun m -> { m with proposals = m.proposals @ [ next ] }))
      Team_proposal)
;;

(* assassinate *)
let assassinate t target =
  expect t ~step:"assassinate" Assassination;
  check_names ~step:"assassinate" ~among:t.game.players [ target ];
  let is_merlin =
    List.exists t.secret_roles ~f:(fun r ->
      String.equal r.name target && String.equal r.role "MERLIN")
  in
  if is_merlin
  then end_game t Evil_win "Merlin assassinated" ~assassinated:target
  else end_game t Good_win "Three successful missions" ~assassinated:target
;;

(* cancelGame *)
let cancel t ~by =
  if not (equal_game_state t.game.state Active)
  then failwith "Sim.cancel: no game in progress";
  end_game t Canceled ("Canceled by " ^ by)
;;

(* startGame writes one of these per player (the server shuffles [sees]; seating order
   here); endGameTxn deletes them *)
let role_doc t name =
  if not (equal_game_state t.game.state Active)
  then None
  else
    Option.map
      (List.find t.secret_roles ~f:(fun r -> String.equal r.name name))
      ~f:(fun mine ->
        let role = role_exn mine.role in
        { role
        ; sees =
            List.filter_map t.secret_roles ~f:(fun other ->
              Option.some_if
                ((not (String.equal other.name name)) && mem role.sees other.role)
                other.name)
        ; assassin = mine.assassin
        })
;;
