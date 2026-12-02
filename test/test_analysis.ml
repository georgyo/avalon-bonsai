open! Core
open Avalon_core

let lines l = String.concat ~sep:"\n" l
let analyze data = Option.value_exn (Analysis.create data ~role_map:Fixtures.role_map)

let badge_lines t =
  lines
    (List.map (Analysis.get_badges t) ~f:(fun (b : Analysis.badge) ->
       sprintf "- %s: %s" b.title b.body))
;;

(* A clean good win where evil was never placed on a mission. Locks in the badge engine:
   the exact set here matches what the live e2e game produced (Lockdown / Clean sweep / "I
   trust you guys"), plus the deductions that follow from the fixture's roles. *)
let%test_unit "badges for a clean good win" =
  let t = analyze Fixtures.good_win in
  [%test_result: string]
    (badge_lines t)
    ~expect:
      (lines
         [ "- Lockdown: No evil players went on any missions"
         ; "- Clean sweep: Good team dominated the game"
         ; "- I trust you guys: CARL proposed a team that did not include themselves"
         ; "- What a trusting bunch: First mission got approved within 1 try"
         ; "- Universal acclaim: Everyone voted for ALICE's proposal on mission 1"
         ; "- Put me in, coach!: DAVE did not go on a single mission"
         ; "- Cover blown: Morgana approved a team with Merlin"
         ; "- Yes-man: ALICE approved every single proposal"
         ; "- Ghost: DAVE was evil but never went on a single mission"
         ])
;;

let find_body t title =
  match
    List.find (Analysis.get_badges t) ~f:(fun (b : Analysis.badge) ->
      String.equal b.title title)
  with
  | Some b -> b.body
  | None -> "<absent>"
;;

(* Guards the psychic_powers tie-break: ALICE and BOB both have two perfect proposals; the
   badge must name the earliest-seated (ALICE), not whichever a hashtable happens to
   yield. *)
let%test_unit "Actual Merlin tie-break is deterministic (earliest seat)" =
  let t = analyze Fixtures.psychic_tie in
  [%test_result: string]
    (find_body t "Actual Merlin")
    ~expect:"ALICE proposed 2 perfect teams and no bad teams"
;;

(* Guards the proposer_curse tie-break: ALICE and BOB each have three rejected proposals;
   the badge must name the one rejected first (ALICE), matching JS object-insertion order. *)
let%test_unit "Cursed proposer tie-break is deterministic (first rejected)" =
  let mission0 =
    { (List.hd_exn Fixtures.good_win.missions) with
      proposals =
        [ Fixtures.rejected "ALICE" [ "ALICE"; "BOB" ]
        ; Fixtures.rejected "BOB" [ "BOB"; "CARL" ]
        ; Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
        ; Fixtures.rejected "BOB" [ "ALICE"; "BOB" ]
        ; Fixtures.rejected "ALICE" [ "BOB"; "CARL" ]
        ; Fixtures.rejected "BOB" [ "ALICE"; "CARL" ]
        ; Fixtures.approved "ALICE" [ "ALICE"; "BOB" ]
        ]
    }
  in
  let data =
    { Fixtures.good_win with
      missions = mission0 :: List.tl_exn Fixtures.good_win.missions
    }
  in
  let t = analyze data in
  [%test_result: string]
    (find_body t "Cursed proposer")
    ~expect:"ALICE had 3 proposals rejected"
;;

(* A 5-player good win with the given missions (outcome / roles from [good_win]). *)
let five_with missions = analyze { Fixtures.good_win with missions }

(* [pos_neg pos neg title] renders the badge body for [title] in both games. *)
let pos_neg pos neg title = lines [ find_body pos title; find_body neg title ]

(* ----- universal_acclaim ----- *)

(* Positive: [Fixtures.approved] records votes from all 5 players. Negative: the same game
   with only 4-of-5 approval votes on every proposal must not award it. *)
let%test_unit "Universal acclaim: unanimous vs 4-of-5 approvals" =
  let team = [ "ALICE"; "BOB" ] in
  let mission ~proposals =
    Fixtures.make_mission ~state:Success ~size:2 ~team ~proposals ()
  in
  let pos = five_with [ mission ~proposals:[ Fixtures.approved "ALICE" team ] ] in
  let neg =
    five_with
      [ mission
          ~proposals:
            [ Fixtures.approved_by [ "ALICE"; "BOB"; "CARL"; "DAVE" ] "ALICE" team ]
      ]
  in
  [%test_result: string]
    (pos_neg pos neg "Universal acclaim")
    ~expect:(lines [ "Everyone voted for ALICE's proposal on mission 1"; "<absent>" ])
;;

(* Approving the 5th (hammer) proposal is forced, so a unanimous hammer vote is not
   acclaim. Mission 1 goes 5-0 on its hammer proposal: no badge from that mission, and the
   scan carries on to mission 2. The 4th proposal is the last one that counts. *)
let%test_unit "Universal acclaim: a unanimous hammer approval does not count" =
  let team = [ "ALICE"; "BOB" ] in
  let rejections =
    [ Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
    ; Fixtures.rejected "BOB" [ "BOB"; "CARL" ]
    ; Fixtures.rejected "CARL" [ "CARL"; "DAVE" ]
    ; Fixtures.rejected "DAVE" [ "DAVE"; "EVE" ]
    ]
  in
  let m1 proposals = Fixtures.make_mission ~state:Success ~size:2 ~team ~proposals () in
  let hammer = m1 (rejections @ [ Fixtures.approved "EVE" team ]) in
  let fourth = m1 (List.take rejections 3 @ [ Fixtures.approved "DAVE" team ]) in
  let m2 = Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"ALICE" in
  let acclaim missions = find_body (five_with missions) "Universal acclaim" in
  [%test_result: string]
    (lines
       [ acclaim [ hammer ]
       ; find_body (five_with [ hammer ]) "Hammer time"
       ; acclaim [ fourth ]
       ; acclaim [ hammer; m2 ]
       ])
    ~expect:
      (lines
         [ "<absent>"
         ; "Mission 1 went to the 5th proposal (hammer)"
         ; "Everyone voted for DAVE's proposal on mission 1"
         ; "Everyone voted for ALICE's proposal on mission 2"
         ])
;;

(* ----- almost_lost ----- *)

(* A good win after two failed missions, with the given proposals on mission 3. Seats:
   ALICE 0, BOB 1, CARL 2 (good); DAVE 3, EVE 4 (evil). Missions 4 and 5 are approved on
   their 1st proposal under BOB and CARL, whose hammers (4 seats on) are ALICE and BOB, so
   only mission 3 can earn the badge. *)
let two_fails_then ?(players = Fixtures.players) m3_proposals =
  analyze
    { Fixtures.good_win with
      players
    ; missions =
        [ Fixtures.fail ~team:[ "ALICE"; "DAVE" ] ~proposer:"BOB"
        ; Fixtures.fail ~team:[ "BOB"; "CARL"; "EVE" ] ~proposer:"CARL"
        ; Fixtures.make_mission
            ~state:Success
            ~size:2
            ~team:[ "ALICE"; "BOB" ]
            ~proposals:m3_proposals
            ()
        ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
        ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"CARL"
        ]
    }
;;

let skin_of_our_teeth t = find_body t "By the skin of our teeth"

(* The badge is about who would have held the hammer (the 5th proposal) had the table kept
   rejecting. Mission 3 is approved on the 4th proposal, so the hammer is the next seat.
   Positive: approved under CARL (seat 2), hammer DAVE (evil). Negative: approved under
   EVE (seat 4), the hammer wraps around to ALICE (good). The original JS had these two
   the wrong way round. *)
let%test_unit "By the skin of our teeth: awarded iff the hammer seat is evil" =
  let pos =
    two_fails_then
      [ Fixtures.rejected "BOB" [ "BOB"; "DAVE" ]
      ; Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
      ; Fixtures.rejected "EVE" [ "DAVE"; "EVE" ]
      ; Fixtures.approved "CARL" [ "ALICE"; "BOB" ]
      ]
  in
  let neg =
    two_fails_then
      [ Fixtures.rejected "BOB" [ "BOB"; "DAVE" ]
      ; Fixtures.rejected "CARL" [ "CARL"; "DAVE" ]
      ; Fixtures.rejected "DAVE" [ "DAVE"; "EVE" ]
      ; Fixtures.approved "EVE" [ "ALICE"; "BOB" ]
      ]
  in
  [%test_result: string]
    (lines [ skin_of_our_teeth pos; skin_of_our_teeth neg ])
    ~expect:
      (lines
         [ "Good came close to losing on mission 3 when evil team had hammer"
         ; "<absent>"
         ])
;;

(* Only the hammer seat counts, not the proposers in between. Approved on the 1st proposal
   under EVE (seat 4): the hammer is 4 seats on, (4 + 4) mod 5 = DAVE (evil), with ALICE,
   BOB and CARL in between, so the badge fires. Under BOB (seat 1) the hammer is ALICE and
   it must not, even though DAVE and EVE would have proposed before her. Approved on the
   3rd proposal under BOB, the hammer is DAVE again. *)
let%test_unit "By the skin of our teeth: good proposers before the hammer do not matter" =
  let approved_first proposer = [ Fixtures.approved proposer [ "ALICE"; "BOB" ] ] in
  let third_under_bob =
    [ Fixtures.rejected "EVE" [ "DAVE"; "EVE" ]
    ; Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
    ; Fixtures.approved "BOB" [ "ALICE"; "BOB" ]
    ]
  in
  [%test_result: string]
    (lines
       [ skin_of_our_teeth (two_fails_then (approved_first "EVE"))
       ; skin_of_our_teeth (two_fails_then (approved_first "BOB"))
       ; skin_of_our_teeth (two_fails_then third_under_bob)
       ])
    ~expect:
      (lines
         [ "Good came close to losing on mission 3 when evil team had hammer"
         ; "<absent>"
         ; "Good came close to losing on mission 3 when evil team had hammer"
         ])
;;

(* A mission that actually went to the hammer is "Hammer time", not a near miss: mission 3
   is skipped and the scan moves on to mission 4, approved on its 1st proposal under EVE
   with DAVE on the hammer. *)
let%test_unit "By the skin of our teeth: a mission that reached the hammer is skipped" =
  let t =
    analyze
      { Fixtures.good_win with
        missions =
          [ Fixtures.fail ~team:[ "ALICE"; "DAVE" ] ~proposer:"BOB"
          ; Fixtures.fail ~team:[ "BOB"; "CARL"; "EVE" ] ~proposer:"CARL"
          ; Fixtures.make_mission
              ~state:Success
              ~size:2
              ~team:[ "ALICE"; "BOB" ]
              ~proposals:
                [ Fixtures.rejected "EVE" [ "DAVE"; "EVE" ]
                ; Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
                ; Fixtures.rejected "BOB" [ "BOB"; "CARL" ]
                ; Fixtures.rejected "CARL" [ "CARL"; "DAVE" ]
                ; Fixtures.approved "DAVE" [ "ALICE"; "BOB" ]
                ]
              ()
          ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"EVE"
          ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"ALICE"
          ]
      }
  in
  [%test_result: string]
    (skin_of_our_teeth t)
    ~expect:"Good came close to losing on mission 4 when evil team had hammer"
;;

(* Degenerate inputs must not raise. An empty player list skips the badge (the seat modulo
   would divide by zero), matching the hammer guard in game.ml. A proposer who is not in
   the player list counts from "seat -1" as in the JS. Approved on the 1st proposal, the
   hammer is seat (-1 + 4) = 3 = DAVE (evil); that alone would not tell seat -1 from seat
   0, whose hammer EVE is evil too. Approved on the 2nd proposal it is seat (-1 + 3) = 2 =
   CARL (good), where counting from seat 0 would land on DAVE and award the badge. *)
let%test_unit "By the skin of our teeth: empty player list and unknown proposer" =
  let first = [ Fixtures.approved "ZED" [ "ALICE"; "BOB" ] ] in
  let second =
    [ Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
    ; Fixtures.approved "ZED" [ "ALICE"; "BOB" ]
    ]
  in
  [%test_result: string]
    (lines
       [ skin_of_our_teeth (two_fails_then ~players:[] first)
       ; skin_of_our_teeth (two_fails_then first)
       ; skin_of_our_teeth (two_fails_then second)
       ])
    ~expect:
      (lines
         [ "<absent>"
         ; "Good came close to losing on mission 3 when evil team had hammer"
         ; "<absent>"
         ])
;;

(* ----- no_evil_players_on_missions ----- *)

(* A game evil won by five rejections in a row, after the given completed missions. *)
let lost_to_rejections completed = analyze (Fixtures.rejection_loss_after completed)

(* Lockdown must be about missions that actually ran. The original JS also counted the
   PENDING ones (empty team), so a game lost to five rejections claimed "no evil players
   went on any missions" when no mission was sent at all, or "... after mission 1" when
   mission 1 was the only one. One evil-free mission followed by the rejections still
   earns the plain badge: that statement is true. *)
let%test_unit "Lockdown is not awarded for missions that never ran" =
  let m1 team = Fixtures.success ~size:2 ~team ~proposer:"ALICE" in
  [%test_result: string]
    (lines
       [ find_body (lost_to_rejections []) "Lockdown"
       ; find_body (lost_to_rejections [ m1 [ "ALICE"; "DAVE" ] ]) "Lockdown"
       ; find_body (lost_to_rejections [ m1 [ "ALICE"; "BOB" ] ]) "Lockdown"
       ])
    ~expect:(lines [ "<absent>"; "<absent>"; "No evil players went on any missions" ])
;;

(* Evil on mission 1 only, then two evil-free missions: the " after mission 1" variant.
   Evil on a later mission (the evil-win fixture has DAVE on missions 2 and 3): no badge. *)
let%test_unit "Lockdown: evil on mission 1 only vs evil on a later mission" =
  let pos =
    five_with
      [ Fixtures.success ~size:2 ~team:[ "ALICE"; "DAVE" ] ~proposer:"ALICE"
      ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
      ; Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"CARL"
      ; Fixtures.pending_mission ~size:3
      ; Fixtures.pending_mission ~size:3
      ]
  in
  let neg = analyze Fixtures.evil_win in
  [%test_result: string]
    (pos_neg pos neg "Lockdown")
    ~expect:(lines [ "No evil players went on any missions after mission 1"; "<absent>" ])
;;

(* ----- same_team ----- *)

(* Positive: the same pair proposed three times in a row (order within the team must not
   matter). Negative: a different team in between resets the streak. *)
let%test_unit "We made up our minds: streak of 3 identical teams, reset by a different \
               team"
  =
  let mission proposals =
    Fixtures.make_mission ~state:Success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposals ()
  in
  let pos =
    five_with
      [ mission
          [ Fixtures.rejected "ALICE" [ "ALICE"; "BOB" ]
          ; Fixtures.rejected "BOB" [ "BOB"; "ALICE" ]
          ; Fixtures.approved "CARL" [ "ALICE"; "BOB" ]
          ]
      ]
  in
  let neg =
    five_with
      [ mission
          [ Fixtures.rejected "ALICE" [ "ALICE"; "BOB" ]
          ; Fixtures.rejected "BOB" [ "ALICE"; "BOB" ]
          ; Fixtures.rejected "CARL" [ "ALICE"; "CARL" ]
          ; Fixtures.approved "DAVE" [ "ALICE"; "BOB" ]
          ]
      ]
  in
  [%test_result: string]
    (pos_neg pos neg "We made up our minds")
    ~expect:
      (lines [ "The team of ALICE and BOB got proposed 3 times in a row"; "<absent>" ])
;;

(* ----- flip_flopper ----- *)

(* Positive: the identical team gets rejected then approved within a mission; the first
   voter who newly approved (ALICE) is the flip-flopper. Negative: the approved team
   differs from the rejected one. *)
let%test_unit "Flip-flopper: rejected-then-approved identical team" =
  let mission proposals =
    Fixtures.make_mission ~state:Success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposals ()
  in
  let pos =
    five_with
      [ mission
          [ Fixtures.rejected "DAVE" [ "ALICE"; "BOB" ]
          ; Fixtures.approved "EVE" [ "ALICE"; "BOB" ]
          ]
      ]
  in
  let neg =
    five_with
      [ mission
          [ Fixtures.rejected "DAVE" [ "DAVE"; "EVE" ]
          ; Fixtures.approved "EVE" [ "ALICE"; "BOB" ]
          ]
      ]
  in
  [%test_result: string]
    (pos_neg pos neg "Flip-flopper")
    ~expect:
      (lines [ "ALICE rejected then approved the same team on mission 1"; "<absent>" ])
;;

(* ----- rejection_streak ----- *)

(* The streak accumulates ACROSS missions and only an approval resets it. Positive: 2
   rejections at the end of mission 1 plus 2 at the start of mission 2 = 4. Negative: 1 +
   2 = 3 stays under the threshold. *)
let%test_unit "Nobody likes anyone: rejection streak spans mission boundaries" =
  let game m1_proposals =
    five_with
      [ Fixtures.make_mission
          ~state:Fail
          ~num_fails:1
          ~size:2
          ~team:[ "BOB"; "DAVE" ]
          ~proposals:m1_proposals
          ()
      ; Fixtures.make_mission
          ~state:Success
          ~size:3
          ~team:[ "ALICE"; "BOB"; "CARL" ]
          ~proposals:
            [ Fixtures.rejected "DAVE" [ "DAVE"; "EVE"; "ALICE" ]
            ; Fixtures.rejected "EVE" [ "EVE"; "DAVE"; "BOB" ]
            ; Fixtures.approved "ALICE" [ "ALICE"; "BOB"; "CARL" ]
            ]
          ()
      ]
  in
  let pos =
    game
      [ Fixtures.approved "ALICE" [ "BOB"; "DAVE" ]
      ; Fixtures.rejected "BOB" [ "ALICE"; "BOB" ]
      ; Fixtures.rejected "CARL" [ "ALICE"; "CARL" ]
      ]
  in
  let neg =
    game
      [ Fixtures.approved "ALICE" [ "BOB"; "DAVE" ]
      ; Fixtures.rejected "CARL" [ "ALICE"; "CARL" ]
      ]
  in
  [%test_result: string]
    (pos_neg pos neg "Nobody likes anyone")
    ~expect:(lines [ "4 proposals were rejected in a row"; "<absent>" ])
;;

(* ----- perfect_coordination / failure_to_coordinate (need fails_required = 2) ----- *)

(* Same shape as [seven_two_fail] except mission 4 got THREE fail votes — one more than
   required — and mission 5 still completed. *)
let seven_overkill_fails : Types.game_data =
  let s = Fixtures.success_by_team in
  Fixtures.seven_game
    ~outcome_state:Good_win
    ~missions:
      [ s ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE"
      ; s ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
      ; s ~size:3 ~team:[ "ALICE"; "BOB"; "FRAN" ] ~proposer:"CARL"
      ; Fixtures.make_mission
          ~state:Fail
          ~fails_required:2
          ~num_fails:3
          ~size:4
          ~team:[ "DAVE"; "EVE"; "GREG"; "ALICE" ]
          ~proposals:
            [ Fixtures.approved_by
                [ "DAVE"; "EVE"; "GREG"; "ALICE" ]
                "DAVE"
                [ "DAVE"; "EVE"; "GREG"; "ALICE" ]
            ]
          ()
      ; s ~size:4 ~team:[ "ALICE"; "BOB"; "CARL"; "FRAN" ] ~proposer:"EVE"
      ]
;;

(* On the two-fail mission 4: exactly 2 fails from 3 evil = perfect coordination; 3 fails
   from 3 evil = over-failing, which is failure to coordinate instead (the next mission
   completed, so the game demonstrably went on). Each game is the other's negative. *)
let%test_unit "Same wavelength vs Failure to coordinate on the two-fail mission" =
  let exact = analyze Fixtures.seven_two_fail in
  let overkill = analyze seven_overkill_fails in
  [%test_result: string]
    (lines
       [ pos_neg exact overkill "Same wavelength"
       ; pos_neg overkill exact "Failure to coordinate"
       ])
    ~expect:
      (lines
         [ "DAVE, EVE and GREG had perfect coordination on mission 4"
         ; "<absent>"
         ; "DAVE, EVE and GREG had 3 failure votes on mission 4"
         ; "<absent>"
         ])
;;

(* ----- playing_the_long_con (gated on fails_required < 2) ----- *)

(* GREG (evil) rides along on a successful mission 4 without failing. If that mission only
   needs one fail, he was playing the long con; if it needs two, his single fail vote
   could never have flipped it, so no badge. *)
let%test_unit "Playing the long con is not awarded on a two-fail mission" =
  let game ~fails_required =
    let s = Fixtures.success_by_team in
    Fixtures.seven_game
      ~outcome_state:Good_win
      ~missions:
        [ s ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE"
        ; s ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
        ; s ~size:3 ~team:[ "ALICE"; "BOB"; "FRAN" ] ~proposer:"CARL"
        ; Fixtures.make_mission
            ~state:Success
            ~fails_required
            ~size:4
            ~team:[ "ALICE"; "BOB"; "CARL"; "GREG" ]
            ~proposals:
              [ Fixtures.approved_by
                  [ "ALICE"; "BOB"; "CARL"; "GREG" ]
                  "DAVE"
                  [ "ALICE"; "BOB"; "CARL"; "GREG" ]
              ]
            ()
        ; s ~size:4 ~team:[ "ALICE"; "BOB"; "CARL"; "FRAN" ] ~proposer:"EVE"
        ]
  in
  let pos = analyze (game ~fails_required:1) in
  let neg = analyze (game ~fails_required:2) in
  [%test_result: string]
    (pos_neg pos neg "Playing the long con")
    ~expect:(lines [ "GREG stayed undercover instead of failing mission 4"; "<absent>" ])
;;

(* ----- psychic_powers with a two-fail mission ----- *)

(* On the two-fail mission 4, BOB's approved team carries one evil player (GREG) — not
   enough to fail it, so it still counts as a perfect proposal and BOB reaches the
   two-good-proposals threshold. ALICE proposed two all-good teams earlier, but her
   rejected mission-4 team carried two evil players (>= fails_required), which counts as a
   bad proposal and disqualifies her; if that boundary were wrong (evil_count <=
   fails_required counting as good) she would win with three perfect teams instead. *)
let%test_unit "Actual Merlin: one evil on a two-fail mission is still a perfect team" =
  let t =
    analyze
      (Fixtures.seven_game
         ~outcome_state:Good_win
         ~missions:
           [ Fixtures.make_mission
               ~state:Success
               ~size:2
               ~team:[ "ALICE"; "BOB" ]
               ~proposals:
                 [ Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
                 ; Fixtures.approved_by [ "ALICE"; "BOB" ] "BOB" [ "ALICE"; "BOB" ]
                 ]
               ()
           ; Fixtures.make_mission
               ~state:Success
               ~size:3
               ~team:[ "ALICE"; "BOB"; "CARL" ]
               ~proposals:
                 [ Fixtures.rejected "ALICE" [ "ALICE"; "BOB"; "FRAN" ]
                 ; Fixtures.approved_by
                     [ "ALICE"; "BOB"; "CARL" ]
                     "CARL"
                     [ "ALICE"; "BOB"; "CARL" ]
                 ]
               ()
           ; Fixtures.make_mission
               ~state:Success
               ~size:3
               ~team:[ "ALICE"; "BOB"; "FRAN" ]
               ~proposals:
                 [ Fixtures.approved_by
                     [ "ALICE"; "BOB"; "FRAN" ]
                     "DAVE"
                     [ "ALICE"; "BOB"; "FRAN" ]
                 ]
               ()
           ; Fixtures.make_mission
               ~state:Success
               ~fails_required:2
               ~size:4
               ~team:[ "ALICE"; "BOB"; "CARL"; "GREG" ]
               ~proposals:
                 [ Fixtures.rejected "ALICE" [ "ALICE"; "DAVE"; "EVE"; "BOB" ]
                 ; Fixtures.approved_by
                     [ "ALICE"; "BOB"; "CARL"; "GREG" ]
                     "BOB"
                     [ "ALICE"; "BOB"; "CARL"; "GREG" ]
                 ]
               ()
           ; Fixtures.make_mission
               ~state:Success
               ~size:4
               ~team:[ "ALICE"; "BOB"; "CARL"; "FRAN" ]
               ~proposals:
                 [ Fixtures.approved_by
                     [ "ALICE"; "BOB"; "CARL"; "FRAN" ]
                     "EVE"
                     [ "ALICE"; "BOB"; "CARL"; "FRAN" ]
                 ]
               ()
           ])
  in
  [%test_result: string]
    (find_body t "Actual Merlin")
    ~expect:"BOB proposed 2 perfect teams and no bad teams"
;;

(* ----- merlin_sends_evil_team / merlin_proposes_evil_team ----- *)

(* Merlin (ALICE) proposes, approves, and sends a team carrying visible evil (DAVE): both
   Merlin badges fire. *)
let%test_unit "Traitor Merlin and Advanced Merlin: Merlin sends a team with Morgana" =
  let team = [ "ALICE"; "DAVE" ] in
  let t =
    five_with
      [ Fixtures.make_mission
          ~state:Fail
          ~num_fails:1
          ~size:2
          ~team
          ~proposals:[ Fixtures.approved "ALICE" team ]
          ()
      ]
  in
  [%test_result: string]
    (lines [ find_body t "Traitor Merlin"; find_body t "Advanced Merlin" ])
    ~expect:
      (lines
         [ "Merlin sent an evil team with DAVE"
         ; "Merlin proposed and approved a team with DAVE"
         ])
;;

(* Merlin's evil proposal got REJECTED (but he voted for it himself): only the proposal
   badge fires, not the sent-a-team badge. *)
let%test_unit "Advanced Merlin without Traitor Merlin: the evil proposal was rejected" =
  let t =
    five_with
      [ Fixtures.make_mission
          ~state:Success
          ~size:2
          ~team:[ "ALICE"; "BOB" ]
          ~proposals:
            [ Fixtures.rejected_by [ "ALICE"; "DAVE" ] "ALICE" [ "ALICE"; "DAVE" ]
            ; Fixtures.approved "BOB" [ "ALICE"; "BOB" ]
            ]
          ()
      ]
  in
  [%test_result: string]
    (lines [ find_body t "Traitor Merlin"; find_body t "Advanced Merlin" ])
    ~expect:(lines [ "<absent>"; "Merlin proposed and approved a team with DAVE" ])
;;

(* Merlin cannot see Mordred, so a Merlin team whose ONLY evil member is Mordred (GREG)
   must award neither badge — even though Mordred went on to fail the mission. *)
let%test_unit "Merlin badges ignore Mordred, whom Merlin cannot see" =
  let team = [ "ALICE"; "GREG" ] in
  let t =
    analyze
      (Fixtures.seven_game
         ~outcome_state:Good_win
         ~missions:
           [ Fixtures.make_mission
               ~state:Fail
               ~num_fails:1
               ~size:2
               ~team
               ~proposals:[ Fixtures.approved_by Fixtures.seven_players "ALICE" team ]
               ()
           ; Fixtures.pending_mission ~size:3
           ; Fixtures.pending_mission ~size:3
           ; Fixtures.pending_mission ~size:4
           ; Fixtures.pending_mission ~size:4
           ])
  in
  [%test_result: string]
    (lines [ find_body t "Traitor Merlin"; find_body t "Advanced Merlin" ])
    ~expect:(lines [ "<absent>"; "<absent>" ])
;;

(* ----- hammer_time ----- *)

(* Positive: mission 1 approved only on the 5th (hammer) proposal. Negative: approved on
   the 4th. *)
let%test_unit "Hammer time: approval on the 5th proposal only" =
  let team = [ "ALICE"; "BOB" ] in
  let rejections =
    [ Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
    ; Fixtures.rejected "BOB" [ "BOB"; "CARL" ]
    ; Fixtures.rejected "CARL" [ "CARL"; "DAVE" ]
    ; Fixtures.rejected "DAVE" [ "DAVE"; "EVE" ]
    ]
  in
  let game proposals =
    five_with [ Fixtures.make_mission ~state:Success ~size:2 ~team ~proposals () ]
  in
  let pos = game (rejections @ [ Fixtures.approved "EVE" team ]) in
  let neg = game (List.take rejections 3 @ [ Fixtures.approved "DAVE" team ]) in
  [%test_result: string]
    (pos_neg pos neg "Hammer time")
    ~expect:(lines [ "Mission 1 went to the 5th proposal (hammer)"; "<absent>" ])
;;

(* ----- lone_wolf ----- *)

(* Positive: DAVE is the only evil player on a failed mission. Negative: two evil players
   were aboard, so the single fail cannot be pinned on one of them. *)
let%test_unit "Lone wolf: single evil player fails a mission alone" =
  let game team = five_with [ Fixtures.fail ~team ~proposer:"ALICE" ] in
  let pos = game [ "ALICE"; "DAVE" ] in
  let neg = game [ "DAVE"; "EVE" ] in
  [%test_result: string]
    (pos_neg pos neg "Lone wolf")
    ~expect:(lines [ "DAVE single-handedly failed mission 1"; "<absent>" ])
;;

(* ----- one_man_army ----- *)

(* Positive: DAVE is the sole evil player on BOTH failed missions. Negative: the second
   failed mission also carried EVE, so no single player failed them all alone. *)
let%test_unit "One-man army: same lone evil player on every failed mission" =
  let game second_team =
    five_with
      [ Fixtures.fail ~team:[ "BOB"; "DAVE" ] ~proposer:"BOB"
      ; Fixtures.fail ~team:second_team ~proposer:"CARL"
      ; Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"DAVE"
      ; Fixtures.pending_mission ~size:3
      ; Fixtures.pending_mission ~size:3
      ]
  in
  let pos = game [ "ALICE"; "CARL"; "DAVE" ] in
  let neg = game [ "ALICE"; "DAVE"; "EVE" ] in
  [%test_result: string]
    (pos_neg pos neg "One-man army")
    ~expect:
      (lines [ "DAVE was the only evil player on every failed mission"; "<absent>" ])
;;

(* Locks in the badge set for an evil win by assassination — exercises the assassination,
   evil-side, and rejection detectors the good-win fixture never reaches. *)
let%test_unit "badges for an evil win by assassination" =
  let t = analyze Fixtures.evil_win in
  [%test_result: string]
    (badge_lines t)
    ~expect:
      (lines
         [ "- Look, ma, no hands: Evil team won despite not failing any missions"
         ; "- I trust you guys: CARL proposed a team that did not include themselves"
         ; "- What a trusting bunch: First mission got approved within 2 tries"
         ; "- Playing the long con: DAVE stayed undercover instead of failing mission 2"
         ; "- Universal acclaim: Everyone voted for ALICE's proposal on mission 1"
         ; "- Biding my time: DAVE was evil, but only went on successful missions"
         ; "- Put me in, coach!: EVE did not go on a single mission"
         ; "- Cover blown: Morgana approved a team with Merlin"
         ; "- Good luck, Percival: Merlin approved a team with Morgana"
         ; "- Got you fooled: Percival both proposed and approved teams with Morgana"
         ; "- Hard pass: DAVE's proposal on mission 1 was rejected by everyone"
         ; "- Ghost: EVE was evil but never went on a single mission"
         ; "- Dodged a bullet: Mission 2 succeeded despite DAVE being on the team"
         ; "- Bullseye: The assassin correctly identified and killed Merlin"
         ])
;;

(* ----- create refuses canceled games ----- *)

(* A canceled game's missions are largely pending, and several detectors would misfire on
   them (clean_sweep on three equal M_pending states; reversal_of_fortune's Success branch
   on S,S,P,P,P). [create] must return [None] for a canceled outcome so the pure library
   never produces badges for such games. *)
let%test_unit "create returns None for a canceled game" =
  let s = Fixtures.success_by_team in
  let all_pending =
    Fixtures.seven_game
      ~outcome_state:Canceled
      ~missions:
        [ Fixtures.pending_mission ~size:2
        ; Fixtures.pending_mission ~size:3
        ; Fixtures.pending_mission ~size:3
        ; Fixtures.pending_mission ~size:4
        ; Fixtures.pending_mission ~size:4
        ]
  in
  let two_good_missions =
    Fixtures.seven_game
      ~outcome_state:Canceled
      ~missions:
        [ s ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE"
        ; s ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
        ; Fixtures.pending_mission ~size:3
        ; Fixtures.pending_mission ~size:4
        ; Fixtures.pending_mission ~size:4
        ]
  in
  [%test_result: bool]
    (Option.is_none (Analysis.create all_pending ~role_map:Avalonlib.role_map)
     && Option.is_none (Analysis.create two_good_missions ~role_map:Avalonlib.role_map))
    ~expect:true
;;

(* ----- positional mission-pattern badges ----- *)

(* Shared builders for the pattern tests below. Failed missions carry one real fail vote
   so neighboring num_fails-based detectors see coherent data. *)
let fail_m = Fixtures.fail
let success_m ~team ~proposer = Fixtures.success ~size:(List.length team) ~team ~proposer

(* ----- reversal_of_fortune ----- *)

(* Positive: F,F,S,S,S with a good win. Negative: F,F,S,S,F — the pattern requires
   missions 3-5 to share a state, so a differing final mission must not award it. *)
let%test_unit "Reversal of fortune: good wins after losing the first two missions" =
  let game last =
    five_with
      [ fail_m ~team:[ "ALICE"; "DAVE" ] ~proposer:"ALICE"
      ; fail_m ~team:[ "BOB"; "CARL"; "EVE" ] ~proposer:"BOB"
      ; success_m ~team:[ "ALICE"; "BOB" ] ~proposer:"CARL"
      ; success_m ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"DAVE"
      ; last
      ]
  in
  let pos = game (success_m ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"EVE") in
  let neg = game (fail_m ~team:[ "ALICE"; "BOB"; "DAVE" ] ~proposer:"EVE") in
  [%test_result: string]
    (pos_neg pos neg "Reversal of fortune")
    ~expect:(lines [ "Good won the game despite losing first two missions"; "<absent>" ])
;;

(* S,S,F,F,F is the Stunning-comeback branch. Built on the evil-win fixture so the outcome
   matches the story (the branch itself ignores [t.outcome]). *)
let%test_unit "Stunning comeback: evil wins after losing the first two missions" =
  let t =
    analyze
      { Fixtures.evil_win with
        missions =
          [ success_m ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE"
          ; success_m ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
          ; fail_m ~team:[ "ALICE"; "DAVE" ] ~proposer:"CARL"
          ; fail_m ~team:[ "BOB"; "CARL"; "EVE" ] ~proposer:"DAVE"
          ; fail_m ~team:[ "ALICE"; "CARL"; "DAVE" ] ~proposer:"EVE"
          ]
      }
  in
  [%test_result: string]
    (find_body t "Stunning comeback")
    ~expect:"Evil won the game despite losing first two missions"
;;

(* ----- clean_sweep, Fail branch ----- *)

(* Positive: the first three missions all failed (evil-win fixture). Negative: mission 3
   succeeded, so the three states are not all equal. *)
let%test_unit "Nasty, brutish, and short: three failed missions" =
  let game third =
    analyze
      { Fixtures.evil_win with
        missions =
          [ fail_m ~team:[ "ALICE"; "DAVE" ] ~proposer:"ALICE"
          ; fail_m ~team:[ "BOB"; "CARL"; "EVE" ] ~proposer:"BOB"
          ; third
          ; Fixtures.pending_mission ~size:3
          ; Fixtures.pending_mission ~size:3
          ]
      }
  in
  let pos = game (fail_m ~team:[ "CARL"; "EVE" ] ~proposer:"CARL") in
  let neg = game (success_m ~team:[ "ALICE"; "BOB" ] ~proposer:"CARL") in
  [%test_result: string]
    (pos_neg pos neg "Nasty, brutish, and short")
    ~expect:(lines [ "Evil team dominated the game"; "<absent>" ])
;;

(* ----- trojan_horse ----- *)

(* The majority test is [e * 2 > total]: 2 evil of 3 is a majority and fires; 2 evil of 4
   is exactly half and must not. *)
let%test_unit "Trojan horse: 2 evil of 3 is a majority, 2 of 4 is not" =
  let game team = five_with [ fail_m ~team ~proposer:"ALICE" ] in
  let pos = game [ "CARL"; "DAVE"; "EVE" ] in
  let neg = game [ "BOB"; "CARL"; "DAVE"; "EVE" ] in
  [%test_result: string]
    (pos_neg pos neg "Trojan horse")
    ~expect:(lines [ "Mission 1 had a majority evil team (2 of 3)"; "<absent>" ])
;;

(* ----- last_stand ----- *)

(* Positive: S,F,S,F then a completed 5th mission — the score was 2-2 going in. Negative:
   the same first four missions with the finale still pending must not award it. *)
let%test_unit "Last stand: 2-2 after four missions with a completed finale" =
  let game fifth =
    five_with
      [ success_m ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE"
      ; fail_m ~team:[ "BOB"; "CARL"; "DAVE" ] ~proposer:"BOB"
      ; success_m ~team:[ "ALICE"; "CARL" ] ~proposer:"CARL"
      ; fail_m ~team:[ "ALICE"; "CARL"; "EVE" ] ~proposer:"DAVE"
      ; fifth
      ]
  in
  let pos = game (success_m ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"EVE") in
  let neg = game (Fixtures.pending_mission ~size:3) in
  [%test_result: string]
    (pos_neg pos neg "Last stand")
    ~expect:(lines [ "The score was 2-2 going into the final mission"; "<absent>" ])
;;

(* ===== detectors and guards the tests above do not reach ===== *)

(* [bodies t titles] renders the badge body (or "<absent>") for each title, one per line. *)
let bodies t titles = lines (List.map titles ~f:(find_body t))

(* A one-proposal mission of the 7-player table, approved by its own team. *)
let seven_m ?(fails_required = 1) ?(num_fails = 0) ~state team =
  Fixtures.make_mission
    ~state
    ~fails_required
    ~num_fails
    ~size:(List.length team)
    ~team
    ~proposals:[ Fixtures.approved_by team "ALICE" team ]
    ()
;;

(* ----- oberon_gambit / oberon_saboteur ----- *)

(* The 7-player table with GREG playing OBERON instead of MORDRED. *)
let oberon_game missions =
  let oberon role = if String.equal role "MORDRED" then "OBERON" else role in
  let g = Fixtures.seven_game ~missions ~outcome_state:Good_win in
  analyze
    { g with
      roles = List.map g.roles ~f:oberon
    ; outcome =
        Option.map g.outcome ~f:(fun o ->
          { o with
            roles = List.map o.roles ~f:(fun ra -> { ra with role = oberon ra.role })
          })
    }
;;

(* "Oberon's gambit" needs Oberon on a mission with another evil player; "Who did that?"
   additionally needs that mission to fail. Oberon alone earns neither, and without an
   Oberon in the game (GREG as Mordred) the same missions earn neither. *)
let%test_unit "Oberon badges: with allies, alone, on a success, and without Oberon" =
  let with_ally = [ "ALICE"; "DAVE"; "GREG" ] in
  let failed team = [ seven_m ~state:Fail ~num_fails:1 team ] in
  let titles = [ "Oberon's gambit"; "Who did that?" ] in
  [%test_result: string]
    (lines
       [ bodies (oberon_game (failed with_ally)) titles
       ; bodies (oberon_game (failed [ "ALICE"; "BOB"; "GREG" ])) titles
       ; bodies (oberon_game [ seven_m ~state:Success with_ally ]) titles
       ; bodies
           (analyze
              (Fixtures.seven_game ~missions:(failed with_ally) ~outcome_state:Good_win))
           titles
       ])
    ~expect:
      (lines
         [ "Oberon went on mission 1 with evil allies who couldn't see them"
         ; "Oberon failed mission 1 alongside evil allies who didn't know they were there"
         ; "<absent>"
         ; "<absent>"
         ; "Oberon went on mission 1 with evil allies who couldn't see them"
         ; "<absent>"
         ; "<absent>"
         ; "<absent>"
         ])
;;

(* ----- forces_of_evil / big_team_betrayal / all_aboard ----- *)

(* [seven_two_fail] sends all three evil players on mission 4, the largest mission, and
   fails it; every player goes on some mission. "With our powers combined" needs three or
   more evil players: both evil players of a 5-player game going together is not enough. *)
let%test_unit "With our powers combined, Et tu, Brute? and All aboard on the 7-player \
               game"
  =
  let seven = analyze Fixtures.seven_two_fail in
  let five =
    five_with [ Fixtures.fail ~team:[ "ALICE"; "DAVE"; "EVE" ] ~proposer:"ALICE" ]
  in
  let good_win = analyze Fixtures.good_win in
  [%test_result: string]
    (lines
       [ bodies seven [ "With our powers combined"; "Et tu, Brute?"; "All aboard" ]
       ; find_body five "With our powers combined"
       ; bodies good_win [ "Et tu, Brute?"; "All aboard" ]
       ])
    ~expect:
      (lines
         [ "All evil players went on mission 4 together"
         ; "The largest mission (4 players) on mission 4 was failed"
         ; "Every player went on at least one mission"
         ; "<absent>"
         ; "<absent>"
         ; "<absent>"
         ])
;;

(* Both need three completed missions. Positive: S,F,S,S with everyone aboard and the
   3-player mission 2 failed. Negative: the same first two missions, then the game is lost
   to five rejections on mission 3. *)
let%test_unit "All aboard and Et tu, Brute? need three completed missions" =
  let m1 = Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE" in
  let m2 = Fixtures.fail ~team:[ "CARL"; "DAVE"; "EVE" ] ~proposer:"BOB" in
  let pos =
    five_with
      [ m1
      ; m2
      ; Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"CARL"
      ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"DAVE"
      ; Fixtures.pending_mission ~size:3
      ]
  in
  let neg = lost_to_rejections [ m1; m2 ] in
  let titles = [ "All aboard"; "Et tu, Brute?" ] in
  [%test_result: string]
    (lines [ bodies pos titles; bodies neg titles ])
    ~expect:
      (lines
         [ "Every player went on at least one mission"
         ; "The largest mission (3 players) on mission 2 was failed"
         ; "<absent>"
         ; "<absent>"
         ])
;;

(* ----- assassination_analysis / perfect_assassin ----- *)

(* The good-win fixture with each possible assassination target. Hitting a fellow evil
   player (DAVE) or Percival (BOB) earns a badge; a loyal follower (CARL) earns none.
   "Bullseye" needs both Merlin as the target and an evil win: neither a good win naming
   Merlin nor an evil win naming Percival may award it. *)
let%test_unit "assassination badges by target and outcome" =
  let with_target ?(state = Types.Good_win) target =
    analyze
      { Fixtures.good_win with
        outcome =
          Option.map Fixtures.good_win.outcome ~f:(fun o ->
            { o with state; assassinated = Some target })
      }
  in
  let row t =
    String.concat
      ~sep:" | "
      (List.map
         [ "Stabbed in the back"; "Taking a bullet for you"; "Bullseye" ]
         ~f:(find_body t))
  in
  [%test_result: string]
    (lines
       [ row (with_target "DAVE")
       ; row (with_target "BOB")
       ; row (with_target "CARL")
       ; row (with_target "ALICE")
       ; row (with_target ~state:Evil_win "ALICE")
       ; row (with_target ~state:Evil_win "BOB")
       ])
    ~expect:
      (lines
         [ "Evil player got assassinated | <absent> | <absent>"
         ; "<absent> | Percival got assassinated | <absent>"
         ; "<absent> | <absent> | <absent>"
         ; "<absent> | <absent> | <absent>"
         ; "<absent> | <absent> | The assassin correctly identified and killed Merlin"
         ; "<absent> | Percival got assassinated | <absent>"
         ])
;;

(* ----- running_scared ----- *)

(* Positive: both evil players ride a mission and nobody fails it. Negatives: one of them
   did fail it; a lone evil player has nobody to defer to. *)
let%test_unit "No, you do it: two evil players on a mission nobody failed" =
  let game ?(num_fails = 0) ~state team =
    five_with
      [ Fixtures.make_mission
          ~state
          ~num_fails
          ~size:(List.length team)
          ~team
          ~proposals:[ Fixtures.approved "ALICE" team ]
          ()
      ]
  in
  let title = "No, you do it" in
  [%test_result: string]
    (lines
       [ find_body (game ~state:Success [ "ALICE"; "DAVE"; "EVE" ]) title
       ; find_body (game ~state:Fail ~num_fails:1 [ "ALICE"; "DAVE"; "EVE" ]) title
       ; find_body (game ~state:Success [ "ALICE"; "BOB"; "DAVE" ]) title
       ])
    ~expect:
      (lines
         [ "DAVE and EVE went on mission 1 together and nobody failed"
         ; "<absent>"
         ; "<absent>"
         ])
;;

(* ----- player_doesnt_go_on_missions ----- *)

(* The detector takes the first-seated player who missed every mission but the last (here
   DAVE) and looks at the last mission: aboard gives "Here to save the day", absent gives
   "Put me in, coach!". *)
let%test_unit "Here to save the day vs Put me in, coach!" =
  let game last_team =
    five_with
      [ Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE"
      ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"BOB"
      ; Fixtures.success ~size:2 ~team:last_team ~proposer:"CARL"
      ; Fixtures.pending_mission ~size:3
      ; Fixtures.pending_mission ~size:3
      ]
  in
  let titles = [ "Here to save the day"; "Put me in, coach!" ] in
  [%test_result: string]
    (lines
       [ bodies (game [ "CARL"; "DAVE" ]) titles; bodies (game [ "CARL"; "EVE" ]) titles ])
    ~expect:
      (lines
         [ "DAVE did not go on any mission except the last one"
         ; "<absent>"
         ; "<absent>"
         ; "DAVE did not go on a single mission"
         ])
;;

(* ----- contrarian ----- *)

(* EVE never approves a team that gets approved. That takes two approved non-hammer
   proposals: one is not enough, and an approval on the 5th (hammer) proposal does not
   count towards the two. *)
let%test_unit "Contrarian: two approved non-hammer proposals without the player's vote" =
  let team = [ "ALICE"; "BOB" ] in
  let without_eve = Fixtures.approved_by [ "ALICE"; "BOB"; "CARL"; "DAVE" ] in
  let mission proposals =
    Fixtures.make_mission ~state:Success ~size:2 ~team ~proposals ()
  in
  let plain = mission [ without_eve "ALICE" team ] in
  let on_hammer =
    mission
      (List.init 4 ~f:(fun _ -> Fixtures.rejected_by [ "EVE" ] "ALICE" team)
       @ [ without_eve "ALICE" team ])
  in
  [%test_result: string]
    (lines
       [ find_body (five_with [ plain; plain ]) "Contrarian"
       ; find_body (five_with [ plain ]) "Contrarian"
       ; find_body (five_with [ plain; on_hammer ]) "Contrarian"
       ])
    ~expect:
      (lines [ "EVE rejected every proposal that got approved"; "<absent>"; "<absent>" ])
;;

(* ----- evil_everywhere / evil_ghost ----- *)

(* Both need three completed missions. DAVE rides every mission and EVE none: three
   missions earn both badges; two missions followed by a loss to five rejections earn
   neither. With an evil-free third mission only the Ghost remains. *)
let%test_unit "Omnipresent evil and Ghost need three completed missions" =
  let with_dave proposer = Fixtures.success ~size:2 ~team:[ "ALICE"; "DAVE" ] ~proposer in
  let titles = [ "Omnipresent evil"; "Ghost" ] in
  let three third =
    five_with
      [ with_dave "ALICE"
      ; with_dave "BOB"
      ; third
      ; Fixtures.pending_mission ~size:3
      ; Fixtures.pending_mission ~size:3
      ]
  in
  [%test_result: string]
    (lines
       [ bodies (three (with_dave "CARL")) titles
       ; bodies (lost_to_rejections [ with_dave "ALICE"; with_dave "BOB" ]) titles
       ; bodies
           (three (Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"CARL"))
           titles
       ])
    ~expect:
      (lines
         [ "Every mission had at least one evil player"
         ; "EVE was evil but never went on a single mission"
         ; "<absent>"
         ; "<absent>"
         ; "<absent>"
         ; "EVE was evil but never went on a single mission"
         ])
;;

(* ----- the hammer proposal does not count: trusting_bunch / loyal_to_a_fault /
   role_approves_role ----- *)

(* ALICE (Merlin) approves every rejected proposal of mission 1 but not the one that
   finally passes; DAVE (Morgana) approves only that last one, a team with ALICE on it.
   When it passes on the 5th (hammer) proposal, the forced vote is ignored everywhere: the
   mission was not approved "within" any number of tries, ALICE still approved every
   proposal that counts, and Morgana's vote is not trust in Merlin. When it passes on the
   4th proposal instead, all three flip. *)
let%test_unit "hammer approvals count for nothing: trusting bunch, Yes-man, Cover blown" =
  let team = [ "ALICE"; "BOB" ] in
  let rejected = Fixtures.rejected_by [ "ALICE" ] "BOB" [ "BOB"; "CARL" ] in
  let passed = Fixtures.approved_by [ "BOB"; "CARL"; "DAVE" ] "EVE" team in
  let game rejections =
    five_with
      [ Fixtures.make_mission
          ~state:Success
          ~size:2
          ~team
          ~proposals:(List.init rejections ~f:(fun _ -> rejected) @ [ passed ])
          ()
      ]
  in
  let titles = [ "What a trusting bunch"; "Yes-man"; "Cover blown" ] in
  [%test_result: string]
    (lines [ bodies (game 4) titles; bodies (game 3) titles ])
    ~expect:
      (lines
         [ "<absent>"
         ; "ALICE approved every single proposal"
         ; "<absent>"
         ; "First mission got approved within 4 tries"
         ; "<absent>"
         ; "Morgana approved a team with Merlin"
         ])
;;

(* Yes-man also needs at least three proposals to have approved. *)
let%test_unit "Yes-man needs three non-hammer proposals" =
  let m = Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE" in
  [%test_result: string]
    (pos_neg (five_with [ m; m; m ]) (five_with [ m; m ]) "Yes-man")
    ~expect:(lines [ "ALICE approved every single proposal"; "<absent>" ])
;;

(* ----- failure_to_coordinate on a one-fail mission ----- *)

(* DAVE and EVE both fail a mission that needed one fail. It only counts as a failure to
   coordinate if the game went on afterwards: not when the over-failed mission was the
   last one played (third fail of an evil win), and not on mission 5. *)
let%test_unit "Failure to coordinate needs a later mission to have been played" =
  let over =
    Fixtures.make_mission
      ~state:Fail
      ~num_fails:2
      ~size:3
      ~team:[ "ALICE"; "DAVE"; "EVE" ]
      ~proposals:[ Fixtures.approved "ALICE" [ "ALICE"; "DAVE"; "EVE" ] ]
      ()
  in
  let s = Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"BOB" in
  let f = Fixtures.fail ~team:[ "BOB"; "DAVE" ] ~proposer:"CARL" in
  let p = Fixtures.pending_mission ~size:3 in
  let evil_win missions = analyze { Fixtures.evil_win with missions } in
  let title = "Failure to coordinate" in
  [%test_result: string]
    (lines
       [ find_body (five_with [ over; s; s; s; p ]) title
       ; find_body (evil_win [ f; f; over; p; p ]) title
       ; find_body (evil_win [ s; f; s; f; over ]) title
       ])
    ~expect:
      (lines [ "DAVE and EVE had 2 failure votes on mission 1"; "<absent>"; "<absent>" ])
;;

(* ----- trust_you / unanimous_rejection ignore an unvoted proposal ----- *)

(* A PENDING proposal has no team and no votes yet. It is neither a team "that did not
   include" its proposer nor one "rejected by everyone". *)
let%test_unit "a pending proposal earns neither I trust you guys nor Hard pass" =
  let s = Fixtures.success ~size:2 ~team:[ "ALICE"; "BOB" ] ~proposer:"ALICE" in
  let open_mission =
    Fixtures.make_mission
      ~state:M_pending
      ~size:3
      ~team:[]
      ~proposals:[ Fixtures.pending "DAVE" ]
      ()
  in
  let t = five_with [ s; s; s; open_mission; Fixtures.pending_mission ~size:3 ] in
  [%test_result: string]
    (bodies t [ "I trust you guys"; "Hard pass" ])
    ~expect:(lines [ "<absent>"; "<absent>" ])
;;

(* ----- close_call ----- *)

(* On the 7-player two-fail mission a single fail vote does not sink the mission, but the
   team did not dodge anything either: the badge needs zero fail votes. *)
let%test_unit "Dodged a bullet needs a successful mission without any fail vote" =
  let game num_fails =
    analyze
      (Fixtures.seven_game
         ~outcome_state:Good_win
         ~missions:
           [ seven_m
               ~state:Success
               ~fails_required:2
               ~num_fails
               [ "ALICE"; "BOB"; "CARL"; "DAVE" ]
           ])
  in
  [%test_result: string]
    (pos_neg (game 0) (game 1) "Dodged a bullet")
    ~expect:(lines [ "Mission 1 succeeded despite DAVE being on the team"; "<absent>" ])
;;

(* ----- good-win-only badges ----- *)

(* F,F,S,S,S with mission 3 approved on its 2nd proposal under BOB (the hammer would have
   been EVE). As a good win this is both a reversal of fortune and a near miss; the very
   same missions under an evil-win outcome must award neither. *)
let%test_unit "Reversal of fortune and By the skin of our teeth need a good win" =
  let missions =
    [ Fixtures.fail ~team:[ "ALICE"; "DAVE" ] ~proposer:"ALICE"
    ; Fixtures.fail ~team:[ "BOB"; "CARL"; "EVE" ] ~proposer:"BOB"
    ; Fixtures.make_mission
        ~state:Success
        ~size:2
        ~team:[ "ALICE"; "BOB" ]
        ~proposals:
          [ Fixtures.rejected "ALICE" [ "ALICE"; "CARL" ]
          ; Fixtures.approved "BOB" [ "ALICE"; "BOB" ]
          ]
        ()
    ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"DAVE"
    ; Fixtures.success ~size:3 ~team:[ "ALICE"; "BOB"; "CARL" ] ~proposer:"EVE"
    ]
  in
  let titles = [ "Reversal of fortune"; "By the skin of our teeth" ] in
  [%test_result: string]
    (lines
       [ bodies (five_with missions) titles
       ; bodies (analyze { Fixtures.evil_win with missions }) titles
       ])
    ~expect:
      (lines
         [ "Good won the game despite losing first two missions"
         ; "Good came close to losing on mission 3 when evil team had hammer"
         ; "<absent>"
         ; "<absent>"
         ])
;;

(* ----- remaining thresholds and guards ----- *)

(* "Advanced Merlin" needs Merlin's own approval of the evil team he proposed; proposing
   it and then voting against it (only DAVE approves) does not count. *)
let%test_unit "Advanced Merlin needs Merlin to approve his own proposal" =
  let game votes =
    five_with
      [ Fixtures.make_mission
          ~state:Success
          ~size:2
          ~team:[ "ALICE"; "BOB" ]
          ~proposals:
            [ Fixtures.rejected_by votes "ALICE" [ "ALICE"; "DAVE" ]
            ; Fixtures.approved "BOB" [ "ALICE"; "BOB" ]
            ]
          ()
      ]
  in
  [%test_result: string]
    (pos_neg (game [ "ALICE"; "DAVE" ]) (game [ "DAVE" ]) "Advanced Merlin")
    ~expect:(lines [ "Merlin proposed and approved a team with DAVE"; "<absent>" ])
;;

(* "Cursed proposer" needs three rejected proposals by the same player; two are not
   enough. *)
let%test_unit "Cursed proposer needs three rejections" =
  let game rejections =
    five_with
      [ Fixtures.make_mission
          ~state:Success
          ~size:2
          ~team:[ "ALICE"; "BOB" ]
          ~proposals:
            (List.init rejections ~f:(fun _ ->
               Fixtures.rejected_by [ "DAVE"; "EVE" ] "DAVE" [ "DAVE"; "EVE" ])
             @ [ Fixtures.approved "ALICE" [ "ALICE"; "BOB" ] ])
          ()
      ]
  in
  [%test_result: string]
    (pos_neg (game 3) (game 2) "Cursed proposer")
    ~expect:(lines [ "DAVE had 3 proposals rejected"; "<absent>" ])
;;

(* "One-man army" is about several failed missions; a single failed mission with a lone
   evil player is only a "Lone wolf". *)
let%test_unit "One-man army needs two failed missions" =
  let t = five_with [ Fixtures.fail ~team:[ "ALICE"; "DAVE" ] ~proposer:"ALICE" ] in
  [%test_result: string]
    (bodies t [ "Lone wolf"; "One-man army" ])
    ~expect:(lines [ "DAVE single-handedly failed mission 1"; "<absent>" ])
;;

(* "Biding my time" is for an evil player who only ever went on successful missions. DAVE
   rides a successful mission 1; if he is also on the failed mission 2 he was not biding
   his time. *)
let%test_unit "Biding my time: not for an evil player who also went on a failed mission" =
  let game failed_team =
    five_with
      [ Fixtures.success ~size:2 ~team:[ "ALICE"; "DAVE" ] ~proposer:"ALICE"
      ; Fixtures.fail ~team:failed_team ~proposer:"BOB"
      ]
  in
  [%test_result: string]
    (pos_neg
       (game [ "BOB"; "CARL"; "EVE" ])
       (game [ "BOB"; "CARL"; "DAVE" ])
       "Biding my time")
    ~expect:(lines [ "DAVE was evil, but only went on successful missions"; "<absent>" ])
;;

(* ===== game shapes the server really writes ===== *)

(* Evil wins because the table rejected five proposals in a row on mission 1: no mission
   ever ran. The rejection streak is the story of this game. The 5th proposal existing is
   not "Hammer time" (it was rejected, not approved), and nothing may be claimed about
   missions: see the Lockdown test above. *)
let%test_unit "five-rejection loss: rejection streak, but no Hammer time" =
  let t = analyze Fixtures.five_rejection_loss in
  [%test_result: string]
    (bodies t [ "Nobody likes anyone"; "Hammer time"; "Lockdown"; "Hard pass" ])
    ~expect:
      (lines [ "5 proposals were rejected in a row"; "<absent>"; "<absent>"; "<absent>" ])
;;

(* A 10-player table has four evil players, 5-player missions and a 6-vote majority. All
   four evil players go on mission 3 together (Oberon among allies who cannot see him),
   which is also the first majority-evil team; of the two 5-player missions the failed one
   is mission 5; and GREG's lone fail vote on the two-fail mission 4 is neither a dodged
   bullet nor a long con. *)
let%test_unit "badges on a 10-player evil win" =
  let t = analyze Fixtures.ten_evil_win in
  [%test_result: string]
    (bodies
       t
       [ "With our powers combined"
       ; "Trojan horse"
       ; "Oberon's gambit"
       ; "Who did that?"
       ; "Et tu, Brute?"
       ; "Dodged a bullet"
       ; "Playing the long con"
       ; "Universal acclaim"
       ])
    ~expect:
      (lines
         [ "All evil players went on mission 3 together"
         ; "Mission 3 had a majority evil team (4 of 4)"
         ; "Oberon went on mission 3 with evil allies who couldn't see them"
         ; "Oberon failed mission 3 alongside evil allies who didn't know they were there"
         ; "The largest mission (5 players) on mission 5 was failed"
         ; "<absent>"
         ; "<absent>"
         ; "<absent>"
         ])
;;
