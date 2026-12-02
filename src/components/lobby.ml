open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
open Types
open Ui
module D = State.Derived
module N = Vdom.Node
module A = Vdom.Attr
module Dnd = Bonsai_web_drag_and_drop

(** The lobby screens: choosing/creating a lobby, and the pre-game lobby (player list,
    selectable roles, start controls). *)

module Style =
  [%css
  stylesheet
    {|
  .lobby_select { display: flex; justify-content: center; padding: 16px; }
  /* a light card surface: the shared filled text-field/stats styling assumes a light
     background and is unreadable directly on the indigo page */
  .lobby_inner { width: 100%; max-width: 440px; background: #e0f7fa; border-radius: 8px; padding: 24px 20px; box-shadow: 0 2px 6px rgba(0,0,0,0.3); }
  .lobby_buttons { width: 100%; }
  .lobby_form { width: 100%; }
  .link_notice { margin-bottom: 16px; text-align: left; }
  .lobby_buttons .btn { width: 100%; }
  .checkbox_row { display: flex; align-items: center; justify-content: center; gap: 6px; color: #e0f7fa; padding-top: 16px; }
  .hint_on_dark { color: rgba(255,255,255,0.65); }
  .on_dark { color: #e0f7fa; }
  /* gold: a warning that reads on the indigo page */
  .warning_on_dark { color: #f9a825; text-align: center; margin: 0 0 8px; }
  /* the shareable lobby code: the one thing the host needs to read out / long-press */
  .lobby_code { font-size: 2rem; font-weight: 700; letter-spacing: 0.35em; text-align: center; background: #fff; border-radius: 8px; padding: 8px 8px 8px 16px; margin-top: 8px; -webkit-user-select: all; user-select: all; }
  /* drag-to-reorder (toplayer/drag_and_drop) affordances */
  /* (Safari still ignores the unprefixed user-select, which is all the drag library sets) */
  /* touch-action: none, or a touch drag is the browser's to pan: it cancels the pointer,
     and the drag library, which waits for a pointerup, leaves the ghost stuck */
  .drag_handle { touch-action: none; cursor: grab; color: rgba(0,0,0,0.4); display: flex; align-items: center; -webkit-user-select: none; user-select: none; }
  /* a finger-sized hit area, up and down the row, without moving anything */
  @media (pointer: coarse) {
    .drag_handle { position: relative; }
    .drag_handle::before { content: ""; position: absolute; inset: -12px -2px; }
  }
  .drag_handle:active { cursor: grabbing; }
  .drag_ghost { background: #cfd8dc; border-radius: 4px; padding: 4px 12px; box-shadow: 0 3px 8px rgba(0,0,0,0.35); font-weight: 600; opacity: 0.95; }
|}]

(* ---- LobbySelect ---- *)
let lobby_select (local_ graph) =
  let name, set_name = Bonsai.state "" graph in
  let lobby, set_lobby = Bonsai.state "" graph in
  let error, set_error = Bonsai.state "" graph in
  let show_lobby_input, set_show_lobby_input = Bonsai.state false graph in
  let creating, set_creating = Bonsai.state false graph in
  let joining, set_joining = Bonsai.state false graph in
  (* Pre-fill the name field from the signed-in user. Firebase auth resolves after the
     graph is built, so a one-shot read at build time would miss it: instead watch the
     user's name and seed the field when it becomes available, but only while the field is
     still empty (peeked at callback time) so user typing is never clobbered. Only with a
     name the server takes, though: a name that is not one (a Firebase display name such
     as "John Smith") would sit in the field looking fine and get refused.

     The component outlives a sign-in: it is the same one for whoever signs in next, also
     without a reload when one account replaces another. So when the account changes, the
     form starts over, with the new player's name rather than whatever the previous one
     left in it. *)
  let peek_name = Bonsai.peek name graph in
  let player =
    let%arr m = State.value () in
    Option.map m.user ~f:(fun u ->
      u.uid, if Option.is_none (Avalonlib.name_error u.name) then u.name else "")
  in
  let () =
    Bonsai.Edge.on_change'
      player
      ~equal:[%equal: (string * string) option]
      ~callback:
        (let%arr set_name
         and peek_name
         and set_lobby
         and set_error
         and set_show_lobby_input
         and set_creating
         and set_joining in
         fun previous player ->
           let uid = Option.map ~f:fst in
           let user_name = Option.value_map player ~default:"" ~f:snd in
           match previous with
           | Some previous when not ([%equal: string option] (uid previous) (uid player))
             ->
             Effect.Many
               [ set_name user_name
               ; set_lobby ""
               ; set_error ""
               ; set_show_lobby_input false
               ; set_creating false
               ; set_joining false
               ]
           | Some _ | None ->
             if String.is_empty user_name
             then Effect.Ignore
             else (
               match%bind.Effect peek_name with
               | Bonsai.Computation_status.Active "" -> set_name user_name
               | Active _ | Inactive -> Effect.Ignore))
      graph
  in
  let%arr m = State.value ()
  and name
  and set_name
  and lobby
  and set_lobby
  and error
  and set_error
  and show_lobby_input
  and set_show_lobby_input
  and creating
  and set_creating
  and joining
  and set_joining in
  (* What would be sent. The fields hold the raw text during an IME composition and are
     upper-cased when it ends, which a tap on a button or Enter can race; the server
     accepts only upper case. The space a phone keyboard's suggestion leaves after a word,
     and any in a pasted code, would only get the request refused. *)
  let name_sent = String.uppercase (String.strip name) in
  let lobby_sent =
    String.uppercase (String.filter lobby ~f:(fun c -> not (Char.is_whitespace c)))
  in
  (* The server's rules, checked before asking it: its refusal ('Invalid username "BOB2"')
     does not say what is wrong. An empty field only disables the buttons. *)
  let name_error = Avalonlib.name_error name_sent in
  let name_ok = Option.is_none name_error in
  let lobby_ok = Avalonlib.is_lobby_code lobby_sent in
  let shown_error rule_error =
    match rule_error with
    | Some rule_error -> rule_error
    | None -> error
  in
  (* Neither does anything while it is in flight, or while the server would refuse it:
     Enter in the code field, which stays enabled, would send the request again. *)
  let do_create =
    if creating || not name_ok
    then Effect.Ignore
    else
      eff (fun () ->
        run (set_error "");
        run (set_creating true);
        State.create_lobby
          ~name:name_sent
          ~on_ok:(fun () -> run (set_creating false))
          ~on_err:(fun e ->
            run (set_error e);
            run (set_creating false))
          ())
  in
  let do_join =
    if joining || not (name_ok && lobby_ok)
    then Effect.Ignore
    else
      eff (fun () ->
        run (set_error "");
        run (set_joining true);
        State.join_lobby
          ~name:name_sent
          ~lobby:lobby_sent
          ~on_ok:(fun () -> run (set_joining false))
          ~on_err:(fun e ->
            run (set_error e);
            run (set_joining false))
          ())
  in
  let autofocus = A.Always_focus_hook.attr `Read_the_docs__this_hook_is_unpredictable in
  let form =
    if not show_lobby_input
    then
      [ text_field
          ~placeholder:"Your Name"
          ~uppercase:true
          ~autocomplete:"nickname"
          ~value:name
          ~on_input:set_name
          ~extra:[ A.create "maxlength" "20"; autofocus ]
          ()
      ; error_text (shown_error (if String.is_empty name then None else name_error))
      ; div
          ~attrs:[ Ui.col; Ui.ga_2; Style.lobby_buttons ]
          [ btn
              ~attrs:[ Ui.primary ]
              ~disabled:(not name_ok)
              ~loading:creating
              ~on_click:do_create
              [ N.text "Create Lobby" ]
          ; btn
              ~disabled:((not name_ok) || creating)
              ~on_click:(Effect.Many [ set_error ""; set_show_lobby_input true ])
              [ N.text "Join Lobby" ]
          ]
      ]
    else
      [ text_field
          ~placeholder:"Lobby"
          ~label:"Lobby code"
          ~uppercase:true
          ~autocomplete:"off"
          ~value:lobby
          ~on_input:set_lobby
          ~extra:[ A.create "enterkeyhint" "go"; on_enter do_join; autofocus ]
          ()
      ; error_text (shown_error (Avalonlib.lobby_code_error lobby_sent))
      ; div
          ~attrs:[ Ui.col; Ui.ga_2; Style.lobby_buttons ]
          [ btn
              ~attrs:[ Ui.primary ]
              ~disabled:(not lobby_ok)
              ~loading:joining
              ~on_click:do_join
              [ N.text "Join Lobby" ]
          ; btn
              ~disabled:joining
              ~on_click:(Effect.Many [ set_error ""; set_show_lobby_input false ])
              [ N.text "Cancel" ]
          ]
      ]
  in
  (* Each form is keyed, so that switching between them builds the other one afresh and
     its field takes the focus, as it does when the screen appears: the next thing to do
     is to type. *)
  let form =
    N.div
      ~key:(if show_lobby_input then "lobby-form" else "name-form")
      ~attrs:[ Ui.col; Ui.center; Style.lobby_form ]
      form
  in
  (* A sign-in link opened in this browser while somebody was signed in is left unused
     (see [State]), which nobody would otherwise know: they would play on as whoever was
     signed in, believing they were the link's account. *)
  let link_notice =
    match m.ignored_email_link with
    | None -> N.none
    | Some link_email ->
      let who =
        match Option.bind m.user ~f:(fun u -> u.email) with
        | Some email -> "as " ^ email
        | None -> "as a guest"
      in
      card
        ~attrs:(Ui.info_card :: Style.link_notice :: Ui.alert_attrs)
        [ card_text
            [ textf
                "This browser was already signed in %s, so the sign-in link for %s was \
                 not used. To use it, log out and open the link again."
                who
                link_email
            ]
        ; div
            ~attrs:[ Ui.row; Ui.actions ]
            [ btn ~on_click:(eff State.dismiss_ignored_email_link) [ N.text "Dismiss" ] ]
        ]
  in
  let children =
    [ link_notice
    ; form
    ; div ~attrs:[ Ui.pt_8 ] []
    ; Stats.stats_display (Option.bind m.user ~f:(fun u -> u.stats)) m.global_stats
    ]
  in
  {%html|
    <div *{[ Style.lobby_select ]}>
      <div *{[ Ui.col; Ui.center; Style.lobby_inner ]}>*{children}</div>
    </div>
  |}
;;

(* ---- LobbyPlayerList (private) ---- *)

(* A touch pointer is captured by the element it went down on (the icon in the drag
   handle), so its moves would all be reported there, in the source row, and the drag
   library, which reads the drop target off each move's path, would drop the seat back on
   its own row. Releasing the capture lets the moves report the row under the finger. It
   is on the event's target, where the capture is, and a no-op for a mouse. *)
let release_touch_capture =
  A.on_pointerdown (fun ev ->
    eff (fun () ->
      let open Js_of_ocaml in
      Js.Opt.iter ev##.target (fun target ->
        try
          ignore
            (Js.Unsafe.meth_call
               target
               "releasePointerCapture"
               [| Js.Unsafe.inject ev##.pointerId |]
             : unit)
        with
        | _ -> ())))
;;

(* The seat arrows of [player], by id: names are capital letters, unique in a lobby. *)
let arrow_id ~player ~dir =
  sprintf
    "move-%s-%s"
    (match dir with
     | `Up -> "up"
     | `Down -> "down")
    player
;;

(* Put the keyboard focus back on the arrow of [player] that moved them, or on their other
   one when they have reached the end of the list (a disabled arrow takes no focus). The
   rows are not keyed: after a move the focused arrow is the same element in the same row,
   now someone else's, and a second press would move that player back. *)
let refocus_arrow ~player ~dir =
  let open Js_of_ocaml in
  let usable dir =
    Js.Opt.bind
      (Dom_html.document##getElementById (Js.string (arrow_id ~player ~dir)))
      Dom_html.CoerceTo.button
    |> Js.Opt.to_option
    |> Option.filter ~f:(fun button -> not (Js.to_bool button##.disabled))
  in
  let other =
    match dir with
    | `Up -> `Down
    | `Down -> `Up
  in
  Option.iter
    (Option.first_some (usable dir) (usable other))
    ~f:(fun button -> button##focus)
;;

let lobby_player_list (local_ graph) =
  let kick_target, set_kick_target =
    Bonsai.state_opt graph ~sexp_of_model:[%sexp_of: string]
  in
  (* A drag-and-drop "universe": dragging a player's handle (source = player name) onto a
     row (drop target = that row's index) reorders the seating. The on_click ▲▼ arrows are
     kept as an accessible fallback. *)
  let dnd =
    Dnd.create
      ~source_id:(module String)
      ~target_id:(module Int)
      ~on_drop:
        (Bonsai.return (fun name target_idx ->
           eff (fun () ->
             State.set_player_list
               (Util.move_to (State.model ()).player_list ~name ~target_idx))))
      graph
  in
  let ghost =
    Dnd.dragged_element dnd graph ~f:(fun name _graph ->
      let%arr name in
      {%html|<div *{[ Style.drag_ghost ]}>#{name}</div>|})
  in
  (* The confirmation follows the roster: it closes as soon as its player stops being
     kickable (they left, the game started, we are no longer admin or in the lobby), where
     confirming would fail with "No such user", or kick a newcomer of the same name. It is
     cleared rather than hidden, so that it does not come back if the name does. *)
  let kickable =
    let%arr m = State.value () in
    if D.is_admin m && not (D.is_game_in_progress m)
    then (
      let me = D.user_name m in
      List.filter m.player_list ~f:(fun p -> not (String.equal p me)))
    else []
  in
  let peek_kick_target = Bonsai.peek kick_target graph in
  Bonsai.Edge.on_change
    kickable
    ~equal:[%equal: string list]
    ~callback:
      (let%arr set_kick_target and peek_kick_target in
       fun kickable ->
         match%bind.Effect peek_kick_target with
         | Bonsai.Computation_status.Active (Some player)
           when not (List.mem kickable player ~equal:String.equal) -> set_kick_target None
         | Active _ | Inactive -> Effect.Ignore)
    graph;
  (* The players whose kick is in flight: their kick button is busy until the server has
     answered, as a second kick of somebody already gone fails with "No such user". *)
  let kicking, update_kicking =
    Bonsai.state' String.Set.empty ~equal:String.Set.equal graph
  in
  let kick_dialog =
    let%arr kick_target and update_kicking in
    Option.map kick_target ~f:(fun player -> player, update_kicking)
  in
  Ui.modal
    kick_dialog
    ~label:(fun (player, _) -> sprintf "Kick %s?" player)
    ~on_close:
      (let%arr set_kick_target in
       set_kick_target None)
    ~content:(fun (player, update_kicking) ~close ->
      let kick =
        Effect.Many
          [ update_kicking (fun kicking -> Set.add kicking player)
          ; eff (fun () ->
              let settled () =
                run (update_kicking (fun kicking -> Set.remove kicking player))
              in
              State.kick_player player ~on_ok:settled ~on_err:(fun e ->
                Toast.show ~kind:`Error e;
                settled ()))
          ]
      in
      div
        ~attrs:[ Ui.overlay_card ]
        [ card_title ~attrs:[ Ui.title_bar ] [ N.h3 [ textf "Kick %s?" player ] ]
        ; card_text [ textf "Do you wish to kick %s from the lobby?" player ]
        ; div
            ~attrs:[ Ui.row; Ui.actions ]
            [ btn ~on_click:(Effect.Many [ kick; close ]) [ textf "Kick %s" player ]
            ; btn ~on_click:close [ N.text "Cancel" ]
            ]
        ])
    graph;
  let moved, set_moved =
    Bonsai.state_opt graph ~sexp_of_model:[%sexp_of: string * [ `Up | `Down ]]
  in
  Bonsai.Edge.after_display'
    (let%arr moved and set_moved in
     Option.map moved ~f:(fun (player, dir) ->
       Effect.Many [ eff (fun () -> refocus_arrow ~player ~dir); set_moved None ]))
    graph;
  let%arr m = State.value ()
  and set_kick_target
  and kicking
  and set_moved
  and dnd
  and ghost in
  let can_reorder = D.is_admin m && not (D.is_game_in_progress m) in
  let admin_name = Option.value_map (D.admin m) ~default:"" ~f:(fun a -> a.name) in
  let me = D.user_name m in
  let n = List.length m.player_list in
  let item idx player =
    let prepend_icon =
      (* fixed width, so that the names line up whichever icon precedes them *)
      if String.equal player admin_name
      then fa ~fixed_width:true ~label:"Lobby admin" "fas" "fa-star"
      else if String.equal player me
      then fa ~fixed_width:true ~label:"You" "fas" "fa-user"
      else fa ~fixed_width:true "far" "fa-user"
    in
    let arrow dir ~disabled =
      let label, icon =
        match dir with
        | `Up -> "up", "fa-chevron-up"
        | `Down -> "down", "fa-chevron-down"
      in
      icon_button
        ~attrs:[ A.id (arrow_id ~player ~dir) ]
        ~disabled
        ~label:(sprintf "Move %s %s" player label)
        ~on_click:
          (Effect.Many
             [ eff (fun () -> State.move_player ~name:player ~dir)
             ; set_moved (Some (player, dir))
             ])
        (fa "fas" icon)
    in
    let reorder =
      if can_reorder
      then
        [ spanc
            ~attrs:
              [ Style.drag_handle
              ; Dnd.source dnd ~id:player
              ; release_touch_capture
              ; (* no text selection from a drag that starts here: Safari starts one
                   whatever user-select says, and drags it over the names (the library
                   follows pointer events, which this leaves alone) *)
                A.on_mousedown (fun ev ->
                  ev##preventDefault;
                  Effect.Ignore)
              ; Ui.tooltip_text "Drag to reorder seating"
              ]
            [ fa "fas" "fa-grip-lines" ]
        ; arrow `Up ~disabled:(idx = 0)
        ; arrow `Down ~disabled:(idx = n - 1)
        ]
      else []
    in
    let kick_btn =
      if D.is_admin m && (not (String.equal player me)) && not (D.is_game_in_progress m)
      then (
        let busy = Set.mem kicking player in
        [ icon_button
            ~attrs:(if busy then [ A.create "aria-busy" "true" ] else [])
            ~disabled:busy
            ~label:(sprintf "Kick %s" player)
            ~on_click:(set_kick_target (Some player))
            (if busy then spanc ~attrs:[ Ui.spinner ] [] else fa "fas" "fa-xmark")
        ])
      else []
    in
    let prepend = div ~attrs:[ Ui.li_prepend ] (reorder @ [ prepend_icon ]) in
    let li_attrs = if can_reorder then [ Dnd.drop_target dnd ~id:idx ] else [] in
    {%html|
      <li class="v-list-item" *{li_attrs}>
        %{prepend}
        <div *{[ Ui.li_title ]}>#{player}</div>
        *{kick_btn}
      </li>
    |}
  in
  let items = List.mapi m.player_list ~f:item in
  {%html|
    <div *{[ Dnd.sentinel dnd ~name:"lobby-players" ]}>
      <ul class="v-list">*{items}</ul>
      %{ghost}
    </div>
  |}
;;

(* ---- GameLobby ---- *)
let game_lobby (local_ graph) =
  let starting, set_starting = Bonsai.state false graph in
  let in_game_log, set_in_game_log = Bonsai.state false graph in
  let players = lobby_player_list graph in
  let roles = Role_list.selectable_role_list graph in
  let%arr m = State.value ()
  and starting
  and set_starting
  and in_game_log
  and set_in_game_log
  and players
  and roles in
  let num_players = List.length m.player_list in
  let valid_team_size = num_players >= 5 && num_players <= 10 in
  let num_evil =
    Option.value (Avalonlib.get_num_evil_for_game_size num_players) ~default:0
  in
  let lobby_name = Option.value_map m.lobby ~default:"" ~f:(fun l -> l.name) in
  let reason_not_start =
    if num_players < 5
    then
      (* surface the lobby code as a big selectable block: it is the one thing the host
         has to share to fill the lobby *)
      Some
        (N.div
           [ N.text "Need at least 5 players! Invite your friends with the lobby code:"
           ; {%html|<div *{[ Style.lobby_code ]}>#{lobby_name}</div>|}
           ])
    else if num_players > 10
    then Some (N.text "Cannot start game with more than 10 players")
    else if not (D.is_admin m)
    then
      Some
        (textf
           "Waiting for %s to start game..."
           (Option.value_map (D.admin m) ~default:"" ~f:(fun a -> a.name)))
    else None
  in
  let start =
    eff (fun () ->
      run (set_starting true);
      State.start_game
        ~in_game_log
        ~on_ok:(fun () -> run (set_starting false))
        ~on_err:(fun e ->
          Toast.show ~kind:`Error e;
          run (set_starting false))
        ())
  in
  let seating_hint =
    if D.is_admin m && num_players > 2
    then
      {%html|<p *{[ Ui.caption; Style.hint_on_dark ]}>Use the arrows to set seating order</p>|}
    else N.none
  in
  let roles_col =
    if valid_team_size
    then
      {%html|<div *{[ Ui.col6 ]}><p *{[ Ui.label ]}>Special Roles Available</p>%{roles}</div>|}
    else N.none
  in
  let counts =
    if valid_team_size
    then
      {%html|<div *{[ Ui.row; Ui.center ]}><p *{[ Ui.text_h6; Style.on_dark ]}>%{textf "%d players: %d good, %d evil" num_players (num_players - num_evil) num_evil}</p></div>|}
    else N.none
  in
  (* The server deals each team the first of the ticked roles in catalog order, as many as
     it has seats, and nothing tells the players what it left out: say so while the admin
     can still untick something. Advice only, the game can start as it is. *)
  let dropped_warning =
    let dropped =
      Avalonlib.dropped_roles
        ~num_players
        ~selected:(Avalonlib.selected_role_names m.selected_roles)
    in
    if D.is_admin m && valid_team_size && not (List.is_empty dropped)
    then (
      let text =
        sprintf
          "%s will be left out: a %d-player game has only %d evil seats."
          (Util.join_with_and dropped)
          num_players
          num_evil
      in
      {%html|<p *{Ui.caption :: Style.warning_on_dark :: Ui.alert_attrs}>%{fa "fas" "fa-triangle-exclamation"} #{text}</p>|})
    else N.none
  in
  let start_area =
    match reason_not_start with
    | None ->
      btn
        ~attrs:[ Ui.cta_on_dark ]
        ~loading:starting
        ~on_click:start
        [ fa "fas" "fa-play"; N.text "Start Game" ]
    | Some reason ->
      card ~attrs:[ Ui.info_card ] [ card_text ~attrs:[ Ui.center ] [ reason ] ]
  in
  (* A start option, so the admin's alone: only the admin's choice is sent when the game
     starts, and anybody else's box would do nothing. Offered while the lobby fills, too. *)
  let log_option =
    if D.is_admin m
    then (
      let log_attrs =
        [ A.type_ "checkbox"
        ; A.checked_prop in_game_log
        ; A.on_click (fun _ -> set_in_game_log (not in_game_log))
        ]
      in
      {%html|<label *{[ Style.checkbox_row ]}><input *{log_attrs} />#{" In-game log"}</label>|})
    else N.none
  in
  {%html|
    <div *{[ Ui.container ]}>
      <div *{[ Ui.row; Ui.wrap; Ui.start ]}>
        <div *{[ Ui.col6 ]}>
          <p *{[ Ui.label ]}>Players</p>
          %{players}
          %{seating_hint}
        </div>
        %{roles_col}
      </div>
      %{counts}
      %{dropped_warning}
      <div *{[ Ui.row; Ui.center; Ui.pt_2 ]}>%{start_area}</div>
      %{log_option}
      <div *{[ Ui.col; Ui.center; Ui.pt_6 ]}>%{feedback_link "Send feedback"}</div>
    </div>
  |}
;;
