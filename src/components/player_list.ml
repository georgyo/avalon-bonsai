open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
open Types
open Ui
module D = State.Derived
module N = Vdom.Node
module A = Vdom.Attr

(** The in-game participants panel: the live player list (with proposer crown, hammer, and
    per-player vote-status icons) and a tab toggle to the role list. Uses only shared
    {!Ui} styling. *)

module Style =
  [%css
  stylesheet
    {|
  /* the tick of a player on the team being voted on or sent: a coloured, read-only mark
     in the checkbox's place (Vue's readonly v-checkbox-btn), the size of a checkbox, where
     a disabled checkbox drew grey on grey */
  .team_mark { display: inline-flex; align-items: center; justify-content: center; width: 18px; height: 18px; font-size: 18px; line-height: 18px; color: #3949ab; }
  /* the proposer's crown and the proposal number on it, sized up (as the Vue client's
     were) so the number reads at a glance: 12px type on a 20px crown, in a 28px box that
     fits the marker column ([Ui.li_mid]) on a phone too. The negative margins keep the
     box from making the proposer's row taller than the others. Its own numeral class
     rather than Ui's [layers_text], whose size would compete with it. */
  .crown { font-size: 1.25em; margin: -3px 0; }
  .crown_numeral { font-size: 0.6em; font-weight: 700; color: #212121; }
|}]

(* ---- GamePlayerList (private) ---- *)
let game_player_list ~selected ~update_selected =
  let%arr m = State.value ()
  and selected
  and update_selected in
  match D.game m, D.role m with
  | Some g, role_doc ->
    let me = D.user_name m in
    let phase = Game.phase g in
    let assassin = Option.value_map role_doc ~default:false ~f:(fun r -> r.assassin) in
    let team_size =
      Option.value_map g.current_mission ~default:1 ~f:(fun mi -> mi.team_size)
    in
    let max_selected =
      match phase with
      | Team_proposal -> team_size
      | _ -> 1
    in
    (* computed from the selection as it is when the toggle is applied, not as it was at
       the last render: two clicks before the next frame both count *)
    let toggle name =
      update_selected (fun selected ->
        let next =
          if List.mem selected name ~equal:String.equal
          then List.filter selected ~f:(fun x -> not (String.equal x name))
          else selected @ [ name ]
        in
        if List.length next > max_selected
        then List.drop next (List.length next - max_selected)
        else next)
    in
    let enable_checkbox name =
      match phase with
      | Team_proposal ->
        Option.value_map g.current_proposer ~default:false ~f:(String.equal me)
      | Assassination -> assassin && not (String.equal name me)
      | _ -> false
    in
    let on_team (p : proposal option) name =
      Option.exists p ~f:(fun (p : proposal) -> List.mem p.team name ~equal:String.equal)
    in
    let voted_on (p : proposal) name = List.mem p.votes name ~equal:String.equal in
    (* the proposal the status icons describe: the one being voted on or carried out,
       otherwise the last one made *)
    let shown_proposal =
      match phase with
      | Team_proposal | Assassination -> Game.last_proposal g
      | Proposal_vote | Mission_vote -> g.current_proposal
      | Unknown_phase _ -> None
    in
    let voting = equal_phase phase Proposal_vote in
    let selected_for_mission name =
      (match phase with
       | Proposal_vote | Mission_vote -> true
       | _ -> false)
      && on_team g.current_proposal name
    in
    let was_on_last name = on_team shown_proposal name in
    let has_voted name =
      voting && Option.exists g.current_proposal ~f:(fun p -> voted_on p name)
    in
    let waiting name = voting && not (has_voted name) in
    (* outside the vote, how the player voted on the shown proposal, if there is one *)
    let approved name =
      (not voting) && Option.exists shown_proposal ~f:(fun p -> voted_on p name)
    in
    let rejected name =
      (not voting) && Option.exists shown_proposal ~f:(fun p -> not (voted_on p name))
    in
    (* amber-gold reads on the light list where pure yellow #fcfc00 vanished *)
    let crown_color = if g.current_proposal_idx < 4 then "#f9a825" else "#cc0808" in
    (* player names are unique, but only letters by the server's rules: seat numbers make
       ids that are valid whatever the name *)
    let box_id idx = sprintf "game-player-%d" idx in
    let status_icons name =
      (* one decision for each icon and its line of Vue's tooltipText (what the otherwise
         cryptic icons say, on hover, on a tap and to assistive tech), so the two cannot
         drift apart *)
      let statuses =
        List.filter_opt
          [ (* the ring goes around the vote icon, as in the Vue client *)
            (if was_on_last name
             then
               Some
                 ( fa ~color:"#629ec1" ~attrs:[ Ui.layer_grow ] "far" "fa-circle"
                 , "was on the last proposed team" )
             else None)
          ; (let front = [ Ui.layer_front ] in
             if waiting name
             then
               Some
                 ( fa ~color:"#4c4c4c" ~attrs:front "fas" "fa-ellipsis-h"
                 , "is currently voting on the proposal" )
             else if has_voted name
             then
               Some
                 ( fa ~color:"#4c4c4c" ~attrs:front "fas" "fa-vote-yea"
                 , "has submitted a vote for the proposed team" )
             else if approved name
             then
               Some
                 ( fa ~color:"#2e7d32" ~attrs:front "far" "fa-thumbs-up"
                 , "approved the last team" )
             else if rejected name
             then
               Some
                 ( fa ~color:"#c62828" ~attrs:front "far" "fa-thumbs-down"
                 , "rejected the last team" )
             else None)
          ]
      in
      match List.unzip statuses with
      | [], _ -> N.none
      | icons, states ->
        fa_layers
          ~attrs:(Ui.explained (sprintf "%s %s" name (Util.join_with_and states)))
          icons
    in
    let item idx name =
      let checkbox =
        if enable_checkbox name
        then
          N.input
            ~attrs:
              [ A.type_ "checkbox"
              ; A.id (box_id idx)
              ; A.checked_prop (List.mem selected name ~equal:String.equal)
              ; A.on_click (fun _ -> toggle name)
              ]
            ()
        else if selected_for_mission name
        then
          fa
            ~label:"On the proposed team"
            ~attrs:[ Style.team_mark ]
            "fas"
            "fa-square-check"
        else N.none
      in
      let marker =
        if Option.value_map g.current_proposer ~default:false ~f:(String.equal name)
        then
          (* the numeral is which proposal of the mission this is: the name says it *)
          fa_layers
            ~attrs:
              (Style.crown
               :: Ui.explained
                    ~label:
                      (sprintf
                         "%s is proposing the next team (proposal %d of 5)"
                         name
                         (g.current_proposal_idx + 1))
                    (sprintf "%s is proposing the next team" name))
            [ fa ~color:crown_color "fas" "fa-crown"
            ; spanc
                ~attrs:[ Style.crown_numeral ]
                [ N.text (Int.to_string (g.current_proposal_idx + 1)) ]
            ]
        else if Option.value_map g.hammer ~default:false ~f:(String.equal name)
        then
          spanc
            ~attrs:
              (Ui.explained
                 (sprintf
                    "%s has the hammer: the fifth proposal of this mission is theirs, \
                     and if it is rejected, evil wins"
                    name))
            [ fa "fas" "fa-hammer" ]
        else N.none
      in
      (* Only the name labels the checkbox ([for]): clicking it toggles the box, and the
         box is announced as the player's name alone, not with the crown's numeral or the
         marker's explanation. The marker stays outside the label, so a tap on it explains
         it rather than toggling the box. *)
      let title =
        if enable_checkbox name
        then N.label ~attrs:[ Ui.li_title; A.for_ (box_id idx) ] [ N.text name ]
        else N.div ~attrs:[ Ui.li_title ] [ N.text name ]
      in
      {%html|
        <li class="v-list-item">
          <div *{[ Ui.li_prepend ]}>%{checkbox}</div>
          <div *{[ Ui.li_mid ]}>%{marker}</div>
          %{title}
          <div *{[ Ui.li_append ]}>%{status_icons name}</div>
        </li>
      |}
    in
    let items = List.mapi (Game.players g) ~f:item in
    {%html|<ul class="v-list">*{items}</ul>|}
  | None, _ -> N.none
;;

(* ---- GameParticipants ---- *)
let game_participants ~selected ~update_selected (local_ graph) =
  let tab, set_tab = Bonsai.state "players" graph in
  let players = game_player_list ~selected ~update_selected in
  let role_list = Role_list.role_list_view graph in
  let%arr m = State.value ()
  and tab
  and set_tab
  and players
  and role_list in
  match D.game m with
  | None -> N.none
  | Some g ->
    let role_objs = Game.role_infos g in
    let body = if String.equal tab "players" then players else role_list role_objs in
    let strip =
      (* this strip sits directly on the indigo page, not on a light card *)
      tab_strip
        ~label:"Participants"
        ~tab_attrs:[ Ui.tab_dark ]
        ~active:(if String.equal tab "players" then 0 else 1)
        ~on_select:(fun i -> set_tab (if i = 0 then "players" else "roles"))
        [ [ N.text "Players" ]; [ N.text "Roles" ] ]
    in
    {%html|
      <div>
        %{strip}
        %{body}
      </div>
    |}
;;
