open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
open Types
open Ui
module D = State.Derived
module N = Vdom.Node

(** The mission track: a tab strip of the five missions and the detail panel for the
    selected one. *)

module Style =
  [%css
  stylesheet
    {|
  /* mission tabs keep a light-blue fill (Vuetify bg-light-blue-lighten-4) under the indicator */
  .tab_mission { background: #b3e5fc; border-radius: 0; }
  /* keep the fill on hover: Ui's .tab:hover would replace it with a 4% black over the
     indigo page (the doubled class outranks it whatever the stylesheet order) */
  @media (hover: hover) {
    .tab_mission.tab_mission:hover:not(:disabled) { background: #acdcf2; }
  }
  .mission_panel { margin-top: 4px; }
  .bg_fail { background: #ffcdd2; }
  .bg_success { background: #c8e6c9; }
  .bg_pending { background: #eceff1; }
  .panel_header { font-size: 1rem; font-weight: 600; }
  .panel_detail { font-size: 0.8rem; color: rgba(0,0,0,0.6); margin-top: 2px; }
  .status_chip { font-size: 0.7rem; font-weight: 700; padding: 2px 8px; border-radius: 10px; color: #fff; vertical-align: middle; }
  .chip_current { background: #3949ab; }
  .chip_success { background: #2e7d32; }
  .chip_fail { background: #c62828; }
  /* blue grey: muted beside the others, but white on it still reads (5.4:1; the 35%
     black it replaces was 2.8:1 on the pending panel) */
  .chip_pending { background: #546e7a; }
  /* the mission icons, sized as in the Vue client, so that the team size on a pending
     mission (0.55em of this) reads at a glance: about 14px, 19px on wider screens */
  .mission_icon { font-size: 1.8em; }
  @media (min-width: 600px) { .mission_icon { font-size: 2.5em; } }
  /* small red "needs two fails" dot in the upper-right of a mission icon
     (position: absolute opts out of the fa-layers centering grid) */
  .fails_dot { position: absolute; font-size: 0.5em; color: #c62828; left: auto; right: 6%; top: 4%; width: auto; }
|}]

let game_missions (local_ graph) =
  let active, set_active = Bonsai.state 0 graph in
  (* follow the current mission as the game progresses (original watched
     currentMissionIdx) *)
  let midx =
    let%arr m = State.value () in
    match D.game m with
    | Some g -> g.current_mission_idx
    | None -> -1
  in
  let () =
    Bonsai.Edge.on_change
      midx
      ~equal:Int.equal
      ~callback:
        (let%arr set_active in
         fun i -> if i >= 0 && i < 5 then set_active i else Effect.return ())
      graph
  in
  let%arr m = State.value ()
  and active
  and set_active in
  match D.game m with
  | None -> N.none
  | Some g ->
    let missions = Game.missions g in
    let is_future idx =
      idx > 0
      &&
      match List.nth missions (idx - 1) with
      | Some prev -> equal_mission_state prev.state M_pending
      | None -> false
    in
    let tab_icon idx (mission : mission) =
      let base =
        match mission.state with
        | M_pending ->
          [ fa ~color:(if is_future idx then "gray" else "black") "far" "fa-circle"
          ; spanc ~attrs:[ Ui.layers_text ] [ N.text (Int.to_string mission.team_size) ]
          ]
        | Fail -> [ fa ~color:"#c62828" "far" "fa-times-circle" ]
        | Success -> [ fa ~color:"#2e7d32" "far" "fa-check-circle" ]
      in
      (* A red dot marks a mission that needs two fails (the 4th in 7+ player games). *)
      let dot =
        if mission.fails_required > 1
        then [ spanc ~attrs:[ Style.fails_dot ] [ fa ~color:"red" "fas" "fa-circle" ] ]
        else []
      in
      fa_layers ~attrs:[ Style.mission_icon ] (base @ dot)
    in
    let panel idx (mission : mission) =
      let bg =
        match mission.state with
        | Fail -> Style.bg_fail
        | Success -> Style.bg_success
        | M_pending -> Style.bg_pending
      in
      let header =
        let status, chip =
          if idx = g.current_mission_idx && not (equal_phase (Game.phase g) Assassination)
          then "CURRENT", Style.chip_current
          else (
            match mission.state with
            | Success -> "SUCCESS", Style.chip_success
            | Fail -> "FAIL", Style.chip_fail
            | M_pending -> "PENDING", Style.chip_pending)
        in
        div
          ~attrs:[ Style.panel_header ]
          [ (* the separator is text, not a margin: the header reads "Mission 1: CURRENT"
               to a screen reader and in a copy, as in the Vue client *)
            textf "Mission %d: " (idx + 1)
          ; spanc ~attrs:[ Style.status_chip; chip ] [ N.text status ]
          ; (if mission.num_fails > 0
             then
               textf
                 " (%d %s)"
                 mission.num_fails
                 (if mission.num_fails > 1 then "fails" else "fail")
             else N.none)
          ]
      in
      let detail =
        let content =
          match mission.state with
          | M_pending ->
            [ textf "Team Size: %d" mission.team_size
            ; (if mission.fails_required > 1
               then textf " (%d fails required)" mission.fails_required
               else N.none)
            ]
          | _ -> [ textf "Team: %s" (Util.join_with_and mission.team) ]
        in
        div ~attrs:[ Style.panel_detail ] content
      in
      let log =
        if (Game.data g).in_game_log
        then
          Summary_table.mission_summary_table
            ~players:(Game.players g)
            ~missions:[ mission ]
            ~roles:None
            ~mission_votes:None
        else N.none
      in
      card ~attrs:[ bg; Style.mission_panel ] [ card_text [ header; detail; log ] ]
    in
    let tab_name idx (mission : mission) =
      let current =
        if idx = g.current_mission_idx && not (equal_phase (Game.phase g) Assassination)
        then "current, "
        else ""
      in
      sprintf
        "Mission %d: %s%s"
        (idx + 1)
        current
        (match mission.state with
         | Success -> "succeeded"
         | Fail -> "failed"
         | M_pending ->
           sprintf
             "team of %d%s"
             mission.team_size
             (if mission.fails_required > 1
              then sprintf ", %d fails required" mission.fails_required
              else ""))
    in
    let strip =
      tab_strip
        ~label:"Missions"
        ~aria_labels:(List.mapi missions ~f:tab_name)
        ~tab_attrs:[ Style.tab_mission ]
        ~active
        ~on_select:set_active
        (List.mapi missions ~f:(fun idx mission -> [ tab_icon idx mission ]))
    in
    let panel_node =
      match List.nth missions active with
      | Some mission -> panel active mission
      | None -> N.none
    in
    {%html|<div>%{strip}%{panel_node}</div>|}
;;
