open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
module D = State.Derived
module N = Vdom.Node

(** The in-game board: stacks the mission track, the participants panel, and the action
    pane, and owns the shared team-selection state they read/write. *)

module Style =
  [%css
  stylesheet
    {|
  /* one owned 16px rhythm between sections, and a readable line length on wide screens */
  .game_board { width: 100%; max-width: 720px; margin: 0 auto; display: flex; flex-direction: column; gap: 16px; }
  .game_section { padding: 0; }
|}]

let game_board (local_ graph) =
  let selected, update_selected =
    Bonsai.state' [] graph ~equal:(List.equal String.equal)
  in
  (* clear the team selection whenever the phase, the game lifecycle or the game itself
     changes: keying on the phase alone would let a proposer's checked players survive a
     canceled game into the next game's first proposal (a canceled game keeps its last
     phase), and without the game's identity they would survive a cancel and restart that
     reaches this client as one snapshot, in the same phase and state *)
  let phase_state_and_game =
    let%arr m = State.value () in
    match D.game m with
    | Some g -> Game.phase g, Some (Game.state g), (Game.data g).time_created
    | None -> Types.Unknown_phase "", None, None
  in
  let () =
    Bonsai.Edge.on_change
      phase_state_and_game
      ~equal:[%equal: Types.phase * Types.game_state option * string option]
      ~callback:
        (let%arr update_selected in
         fun _ -> update_selected (fun _ -> []))
      graph
  in
  let missions = Missions.game_missions graph in
  let participants = Player_list.game_participants ~selected ~update_selected graph in
  let actions = Actions.action_pane ~selected graph in
  let%arr missions and participants and actions in
  {%html|
    <div *{[ Style.game_board ]}>
      <div *{[ Style.game_section ]}>%{missions}</div>
      <div *{[ Style.game_section ]}>%{participants}</div>
      <div *{[ Style.game_section ]}>%{actions}</div>
    </div>
  |}
;;
