open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
open Types
open Ui
module D = State.Derived
module N = Vdom.Node
module A = Vdom.Attr

(** The top app bar: the lobby name, the view-role button (which opens a bottom sheet with
    the player's secret role or their stats), and the quit/logout button. *)

module Style =
  [%css
  stylesheet
    {|
  .toolbar { display: flex; align-items: center; gap: 8px; padding: 8px 16px; background: #3949ab; color: #e0f7fa; box-shadow: 0 2px 4px rgba(0,0,0,0.25); }
  .toolbar_email { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 220px; }
  .quit_text { display: inline; }
  /* the name button is capped and its label ellipsized (as in the Vue client), so that a
     20-letter name cannot push the Quit button off a phone screen. The doubled classes
     outrank Ui's .btn whatever the stylesheet order. */
  .role_btn.role_btn { max-width: 160px; }
  .role_btn_text { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }

  /* bottom sheet (view role); [.bottom-sheet] kept global (index.html) so the e2e suite can read the role text.
     [sheet_box] restyles the toplayer modal container from a centered dialog to a
     bottom-anchored, full-width sheet. */
  .sheet_box { position: fixed; inset: auto 0 0 0; margin: 0; width: 100%; max-width: 100vw; max-height: 100vh; border: none; background: transparent; padding: 0; overflow: visible; }
  .sheet_box::backdrop { background: rgba(0,0,0,0.4); }
  .sheet { border-radius: 0; box-shadow: none; margin: 0; }
  /* the Close row is on the card's surface (.card's colour), as a dialog's buttons are,
     not on a band of the sheet's own colour under it */
  .sheet_actions { background: #eceff1; }

  @media (max-width: 599px) {
    .toolbar_email { max-width: 150px; font-size: 0.85rem; }
    .quit_text { display: none; }
    .role_btn.role_btn { max-width: 120px; padding: 8px; }
    /* icon only here: no need for .btn's 88px */
    .quit_btn.quit_btn { min-width: 40px; padding: 8px; }
  }
|}]

(* ---- ViewRoleButton (private) ---- *)
(* The sheet itself rides the shared toplayer modal machinery ([Ui.modal] with a
   bottom-anchored container instead of the centered box), so it gets Esc-to-close,
   click-outside-to-close, focus-trapping and body-scroll lock like the other dialogs; its
   open state stays in [State] ([show_role_sheet]) as before. *)
let view_role_button (local_ graph) =
  let sheet_model =
    let%arr m = State.value () in
    if m.show_role_sheet then Some m else None
  in
  Ui.modal
    ~box_attrs:[ Style.sheet_box ]
    ~label:(fun m -> if D.is_game_in_progress m then "Your role" else "Your stats")
    sheet_model
    ~on_close:(Bonsai.return (eff (fun () -> State.set_show_role_sheet false)))
    ~content:(fun m ~close ->
      let body =
        if not (D.is_game_in_progress m)
        then
          card
            ~attrs:[ Style.sheet ]
            [ card_title
                [ {%html|<div *{[ Ui.fw; Ui.center ]}>When the game starts, you will see your role here.</div>|}
                ]
            ; card_text
                [ div
                    ~attrs:[ Ui.col; Ui.center ]
                    [ N.p [ N.text "Your Stats" ]
                    ; Stats.stats_display
                        (Option.bind m.user ~f:(fun u -> u.stats))
                        m.global_stats
                    ]
                ]
            ]
        else (
          match D.role m with
          | None -> N.none
          | Some rd ->
            card
              ~attrs:[ Style.sheet ]
              [ card_title
                  ~attrs:[ Ui.title_bar ]
                  [ team_icon rd.role.team
                  ; spanc ~attrs:[ Ui.text_h5 ] [ N.text rd.role.name ]
                  ]
              ; card_text
                  [ N.p [ textf "Your role is %s." rd.role.name ]
                  ; N.p [ textf "You are on the %s team." (team_to_string rd.role.team) ]
                  ; N.p [ N.text rd.role.description ]
                  ; (if rd.assassin
                     then (
                       (* the flag, not the role: an ASSASSIN in a game without Merlin has
                          no one to hunt, and another evil role can hold it *)
                       let also =
                         if String.equal rd.role.name "ASSASSIN"
                         then ""
                         else "You are also the ASSASSIN! "
                       in
                       N.p
                         [ N.text
                             (also
                              ^ "It will be up to you to identify MERLIN if the good \
                                 team succeeds 3 missions.")
                         ])
                     else N.none)
                  ; (if List.is_empty rd.sees
                     then N.p [ N.text "You do not see anyone." ]
                     else N.p [ textf "You see %s." (Util.join_with_and rd.sees) ])
                  ]
              ])
      in
      (* a way out that needs neither Esc nor a tap on the dimmed page *)
      let close_row =
        div
          ~attrs:[ Ui.row; Ui.actions; Style.sheet_actions ]
          [ btn ~on_click:close [ N.text "Close" ] ]
      in
      {%html|<div class="bottom-sheet">%{body}%{close_row}</div>|})
    graph;
  let%arr m = State.value () in
  let activator =
    btn
      ~attrs:[ Ui.outlined; Style.role_btn ]
      ~on_click:(eff (fun () -> State.set_show_role_sheet true))
      [ fa "fas" "fa-user"
      ; spanc ~attrs:[ Style.role_btn_text ] [ N.text (D.user_name m) ]
      ]
  in
  {%html|<div>%{activator}</div>|}
;;

(* ---- QuitButton (private) ---- *)
(* A confirmation dialog on the shared [Ui.modal] (focus trap, Esc and click outside,
   inert background, body-scroll lock); its open state is local. Once confirmed, the
   button waits for the server's answer, as the Vue client's did: on a slow connection a
   second press would otherwise send the request again, and its answer ("You are not in
   that lobby") would report a failure of what had in fact worked. It is busy rather than
   disabled, so that the dialog's close can return the keyboard focus to it. *)
let quit_button (local_ graph) =
  let is_open, set_open = Bonsai.state false graph in
  let quitting, set_quitting = Bonsai.state false graph in
  let dialog_model =
    let%arr is_open
    and m = State.value ()
    and set_quitting in
    if is_open then Some (m, set_quitting) else None
  in
  let action_desc m = if D.is_game_in_progress m then "Cancel Game" else "Leave Lobby" in
  Ui.modal
    dialog_model
    ~label:(fun (m, _) -> action_desc m ^ "?")
    ~on_close:
      (let%arr set_open in
       set_open false)
    ~content:(fun (m, set_quitting) ~close ->
      let in_game = D.is_game_in_progress m in
      let confirm =
        Effect.Many
          [ set_quitting true
          ; eff (fun () ->
              let on_ok () = run (set_quitting false) in
              let on_err msg =
                Toast.show ~kind:`Error msg;
                run (set_quitting false)
              in
              if in_game
              then State.cancel_game ~on_ok ~on_err ()
              else State.leave_lobby ~on_ok ~on_err ())
          ; close
          ]
      in
      dialog
        ~title:[ N.h3 [ textf "%s?" (action_desc m) ] ]
        ~actions:
          [ btn ~on_click:confirm [ N.text (action_desc m) ]
          ; btn ~on_click:close [ N.text "Nevermind" ]
          ]
        [ N.text
            ((if in_game then "The current game will be canceled! " else "")
             ^ "Are you sure you want to proceed?")
        ])
    graph;
  let%arr set_open and quitting in
  let activator =
    (* named for when the label is hidden (phones), and for its icon *)
    btn
      ~attrs:[ Ui.outlined; Style.quit_btn; A.create "aria-label" "Quit" ]
      ~busy:quitting
      ~on_click:(set_open true)
      [ fa "fas" "fa-right-from-bracket"
      ; spanc ~attrs:[ Style.quit_text ] [ N.text "Quit" ]
      ]
  in
  {%html|<div>%{activator}</div>|}
;;

(* ---- GameToolbar ---- *)
let game_toolbar (local_ graph) =
  let view_role = view_role_button graph in
  let in_lobby =
    let%arr m = State.value () in
    Option.is_some m.user
    &&
    match m.lobby with
    | Some l -> not (String.is_empty l.name)
    | None -> false
  in
  (* The Quit button, and its dialog, exist only while the bar is a lobby's: a dialog left
     open when the player is kicked or the lobby goes away closes with it, instead of
     offering to leave a lobby the player is no longer in, and the next lobby starts with
     a fresh one. *)
  let quit =
    match%sub in_lobby with
    | true -> Ui.reset_on_deactivate quit_button graph
    | false -> Bonsai.return N.none
  in
  let%arr m = State.value ()
  and view_role
  and in_lobby
  and quit in
  if in_lobby
  then (
    let lobby_label = Option.value_map m.lobby ~default:"" ~f:(fun l -> l.name) in
    {%html|
      <header *{[ Style.toolbar ]}>
        <div *{[ Ui.row; Ui.center_v ]}>%{fa "fas" "fa-location-dot"}<span *{[ A.class_ "lobby-name" ]}>#{lobby_label}</span></div>
        <div *{[ Ui.spacer ]}></div>
        %{view_role}
        %{quit}
      </header>
    |})
  else (
    let email = Option.value (Option.bind m.user ~f:(fun u -> u.email)) ~default:"" in
    let logout =
      btn
        ~attrs:[ Ui.outlined ]
        ~on_click:(eff State.logout)
        [ fa "fas" "fa-right-from-bracket"; N.text "Logout" ]
    in
    {%html|
      <header *{[ Style.toolbar ]}>
        <span *{[ Style.toolbar_email ]}>#{email}</span>
        <div *{[ Ui.spacer ]}></div>
        %{logout}
      </header>
    |})
;;
