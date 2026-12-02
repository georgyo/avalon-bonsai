open! Core
open Bonsai_web
open Avalon_core
open Types
open Ui
module N = Vdom.Node
module A = Vdom.Attr

(** The per-player mission summary grid (one row per player, columns per proposal/result),
    shown in the in-game log and the end-game dialog. *)

module Style =
  [%css
  stylesheet
    {|
  .summary_table { border-collapse: collapse; font-size: 0.875rem; }
  .summary_table tr { height: 2.2em; }
  .summary_table td, .summary_table th { width: 1.7em; padding: 0 4px; text-align: center; font-weight: inherit; }
  .summary_table tr:nth-child(even) { background: #ffffff; }
  .summary_table tr:nth-child(odd) { background: #eceff1; }
  /* (scoped like the cell rule above, or its centring wins). The names stay in view when
     a wide table is scrolled sideways (on a phone): the cell sticks to the left edge, on
     the row's own opaque stripe, and the other cells slide under it. */
  .summary_table .player_name { border-left: 1px solid rgba(0,0,0,0.25); white-space: nowrap; text-align: left; max-width: 120px; overflow: hidden; text-overflow: ellipsis; position: sticky; left: 0; z-index: 1; background-color: inherit; }
  .role_cell { border-right: 1px solid rgba(0,0,0,0.25); white-space: nowrap; }
  .mission_result { border-right: 1px solid rgba(0,0,0,0.25); }
  /* allegiance tint on the reveal columns: the table communicates teams at a glance. An
     overlay, not a background colour, which would take the place of the opaque stripe
     the sticky name cell needs. */
  .team_good { background-image: linear-gradient(rgba(21,101,192,0.10), rgba(21,101,192,0.10)); }
  .team_evil { background-image: linear-gradient(rgba(198,40,40,0.12), rgba(198,40,40,0.12)); }
  /* Vue's small-screen compaction: narrower cells and a shorter name column (after the
     rules above, which it overrides) */
  @media (max-width: 599px) {
    .summary_table td, .summary_table th { padding: 0 2px; width: 1.5em; }
    .summary_table .player_name { max-width: 80px; font-size: 0.85em; }
  }
|}]

let mission_summary_table
  ~players
  ~(missions : mission list)
  ~(roles : role_assignment list option)
  ~(mission_votes : bool String.Map.t list option)
  =
  let proposals_of (m : mission) =
    List.filter m.proposals ~f:(fun p -> not (List.is_empty p.team))
  in
  let cell_for player (proposal : proposal) =
    let is_proposer = String.equal proposal.proposer player in
    let on_team = List.mem proposal.team player ~equal:String.equal in
    let vote =
      match proposal.state with
      | Pending -> None
      | _ -> Some (List.mem proposal.votes player ~equal:String.equal)
    in
    (* what the stacked icons say, for assistive tech (an image needs a name, so a cell
       without icons gets none) *)
    let said =
      List.filter_opt
        [ Option.some_if is_proposer "proposer"
        ; Option.some_if on_team "on the team"
        ; Option.map vote ~f:(fun approved -> if approved then "approved" else "rejected")
        ]
    in
    let attrs =
      if List.is_empty said
      then []
      else [ A.create "role" "img"; A.create "aria-label" (String.concat ~sep:", " said) ]
    in
    fa_layers
      ~attrs
      (List.filter_opt
         [ (* the proposer's disc and the team ring go around the vote, as in Vue *)
           (if is_proposer
            then Some (fa ~color:"#f9a825" ~attrs:[ Ui.layer_grow ] "fas" "fa-circle")
            else None)
         ; (if on_team
            then Some (fa ~color:"#629ec1" ~attrs:[ Ui.layer_grow ] "far" "fa-circle")
            else None)
         ; Option.map vote ~f:(fun approved ->
             let front = [ Ui.layer_front ] in
             if approved
             then fa ~color:"#2e7d32" ~attrs:front "far" "fa-thumbs-up"
             else fa ~color:"#c62828" ~attrs:front "far" "fa-thumbs-down")
         ])
  in
  let row player =
    let team_tint =
      match roles with
      | None -> []
      | Some rs ->
        (match
           List.find rs ~f:(fun r -> String.equal r.name player)
           |> Option.bind ~f:(fun r -> Map.find Avalonlib.role_map r.role)
         with
         | Some { team = Good; _ } -> [ Style.team_good ]
         | Some { team = Evil; _ } -> [ Style.team_evil ]
         | None -> [])
    in
    let role_cell =
      match roles with
      | Some rs ->
        let r = List.find rs ~f:(fun r -> String.equal r.name player) in
        [ N.td
            ~attrs:(Style.role_cell :: team_tint)
            [ N.text (Option.value_map r ~default:"" ~f:(fun r -> r.role)) ]
        ]
      | None -> []
    in
    let mission_cells =
      List.concat_mapi missions ~f:(fun midx m ->
        let prop_cells =
          List.map (proposals_of m) ~f:(fun p -> N.td [ cell_for player p ])
        in
        let result_cell =
          match mission_votes with
          | Some mv ->
            if List.mem m.team player ~equal:String.equal
            then (
              let v =
                Option.bind (List.nth mv midx) ~f:(fun map -> Map.find map player)
              in
              [ N.td
                  ~attrs:[ Style.mission_result ]
                  [ (match v with
                     | Some true ->
                       fa ~label:"played success" ~color:"green" "fas" "fa-check-circle"
                     | _ -> fa ~label:"played fail" ~color:"red" "fas" "fa-times-circle")
                  ]
              ])
            else [ N.td ~attrs:[ Style.mission_result ] [] ]
          | None -> []
        in
        prop_cells @ result_cell)
    in
    N.tr
      ([ N.th
           ~attrs:(A.create "scope" "row" :: Style.player_name :: team_tint)
           [ spanc ~attrs:[ Ui.fw ] [ N.text player ] ]
       ]
       @ role_cell
       @ mission_cells)
  in
  N.table
    ~attrs:[ Style.summary_table; A.create "aria-label" "Mission summary" ]
    (List.map players ~f:row)
;;
