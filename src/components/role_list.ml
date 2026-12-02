open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
open Types
open Ui
module D = State.Derived
module N = Vdom.Node
module A = Vdom.Attr

(** Role lists: the admin-selectable list in the lobby, and the static read-only list
    shown on the in-game participants tab. Uses only the shared {!Ui} styling. *)

(* The dialog describing a role, shared by both lists; returns the setter that opens it.
   It lives as long as its list: the screen's reset (see [View]) closes it when the list
   goes. *)
let role_info_dialog (local_ graph) =
  let info, set_info = Bonsai.state_opt graph ~sexp_of_model:[%sexp_of: role] in
  Ui.modal
    info
    ~label:(fun (role : role) -> role.name)
    ~on_close:
      (let%arr set_info in
       set_info None)
    ~content:(fun (role : role) ~close ->
      div
        ~attrs:[ Ui.overlay_card ]
        [ card_title
            ~attrs:[ Ui.title_bar ]
            [ team_icon role.team; N.h3 [ N.text role.name ] ]
        ; card_text [ N.text role.description ]
        ; div ~attrs:[ Ui.row; Ui.actions ] [ btn ~on_click:close [ N.text "Close" ] ]
        ])
    graph;
  set_info
;;

(* a row's way to its role's description, on touch and keyboard as well as with a mouse *)
let info_button ~set_info (role : role) =
  icon_button
    ~label:(sprintf "About %s" role.name)
    ~on_click:(set_info (Some role))
    (fa "fas" "fa-circle-info")
;;

let selectable_role_list (local_ graph) =
  let set_info = role_info_dialog graph in
  let%arr m = State.value ()
  and set_info in
  let allow = D.is_admin m in
  let selected = m.selected_roles in
  let item (role : role) =
    let is_sel = Set.mem selected role.name in
    let checkbox =
      if allow
      then
        N.input
          ~attrs:
            [ A.type_ "checkbox"
            ; A.checked_prop is_sel
            ; A.on_click (fun _ ->
                eff (fun () -> State.toggle_role ~name:role.name ~selected:(not is_sel)))
            ]
          ()
      else N.none
    in
    (* the checkbox and the role name live in one <label> (display: contents, so the flex
       row layout is untouched): clicking the name toggles the box, and screen readers
       announce the role's name for it *)
    {%html|
      <li class="v-list-item">
        <label *{[ Ui.li_label ]}>
          <div *{[ Ui.li_prepend ]}>%{checkbox}%{team_icon role.team}</div>
          <div *{[ Ui.li_title ]}>#{role.name}</div>
        </label>
        %{info_button ~set_info role}
      </li>
    |}
  in
  let items = List.map Avalonlib.selectable_roles ~f:item in
  {%html|<div><ul class="v-list">*{items}</ul></div>|}
;;

(* static role display (in-game participants tab), with the same info buttons as the
   lobby's list: as in the Vue client, a role's description is a tap away *)
let role_list_view (local_ graph) =
  let set_info = role_info_dialog graph in
  let%arr set_info in
  fun (roles : role list) ->
    let item (role : role) =
      {%html|
        <li class="v-list-item">
          <div *{[ Ui.li_prepend ]}>%{team_icon role.team}</div>
          <div *{[ Ui.li_title ]}>#{role.name}</div>
          %{info_button ~set_info role}
        </li>
      |}
    in
    let items = List.map roles ~f:item in
    {%html|<ul class="v-list">*{items}</ul>|}
;;
