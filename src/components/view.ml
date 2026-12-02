open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Ui
module D = State.Derived
module Session = Avalon_core.Session
module N = Vdom.Node

(** The application root: picks which screen to show (login / lobby-select / lobby / game)
    from {!State}, mounts it (only that one: see [screen]) along with the toolbar and
    event modals, and starts the Bonsai app.

    The screens themselves live in their own component modules — {!Login}, {!Lobby},
    {!Game_board}, {!Toolbar}, {!Modals} — built from the shared helpers and style
    vocabulary in {!Ui}. *)

(* How long the loading screen is up before it offers a way out as well: long enough not
   to flash past on every load into a lobby, short of the grace period after which the
   connect watchdogs in [State] give up on a listener. *)
let loading_patience = Time_ns.Span.of_int_sec 5

(* Whether the loading screen has been up for [loading_patience]. *)
let loading_for_long (local_ graph) =
  let loading =
    let%arr m = State.value () in
    Option.is_none (D.problem m) && not (D.initialized m)
  in
  let since, set_since = Bonsai.state_opt graph in
  let get_now = Bonsai.Clock.get_current_time graph in
  Bonsai.Edge.on_change
    loading
    ~equal:Bool.equal
    ~callback:
      (let%arr set_since and get_now in
       fun loading ->
         if loading
         then Effect.bind get_now ~f:(fun now -> set_since (Some now))
         else set_since None)
    graph;
  let after_patience =
    Bonsai.Clock.at
      (let%arr since in
       Option.value_map since ~default:Time_ns.epoch ~f:(fun since ->
         Time_ns.add since loading_patience))
      graph
  in
  let%arr since and after_patience in
  Option.is_some since && [%equal: Bonsai.Clock.Before_or_after.t] after_patience After
;;

(* The ways off the loading or connection-problem screen that are on offer (see
   [State.Derived.ways_out]), and the dialog that has the player confirm one: leaving
   cancels a game in progress for everybody, and logging out loses a guest account for
   good. Returns the buttons for the screen.

   A confirmed leave holds its button until the server answers, as the toolbar's Quit
   does: the screen stays up until then, and these screens are the ones a slow connection
   brings up, so a second press is likely; its request would be refused ("You are not in
   that lobby") and report a failure of the leave that had worked. *)
let ways_out (local_ graph) =
  let loading_for_long = loading_for_long graph in
  let offered =
    let%arr m = State.value ()
    and loading_for_long in
    if Option.is_some (D.problem m) || loading_for_long then D.ways_out m else []
  in
  let confirming, set_confirming = Bonsai.state_opt graph in
  let leaving, set_leaving = Bonsai.state false graph in
  (* A confirmation left open is about a screen that has gone. *)
  Bonsai.Edge.on_change
    offered
    ~equal:[%equal: Session.way_out list]
    ~callback:
      (let%arr set_confirming in
       fun (_ : Session.way_out list) -> set_confirming None)
    graph;
  (* the dialog's title, which is also its accessible name *)
  let title : Session.way_out -> string = function
    | Leave_lobby lobby -> sprintf "Leave %s?" lobby
    | Log_out -> "Logout?"
  in
  let dialog_model =
    let%arr confirming and set_leaving in
    Option.map confirming ~f:(fun way -> way, set_leaving)
  in
  Ui.modal
    dialog_model
    ~label:(fun (way, _) -> title way)
    ~on_close:
      (let%arr set_confirming in
       set_confirming None)
    ~content:(fun ((way : Session.way_out), set_leaving) ~close ->
      let warning, action, act =
        match way with
        | Leave_lobby lobby ->
          ( "A game in progress there will be canceled! "
          , "Leave Lobby"
          , Effect.Many
              [ set_leaving true
              ; eff (fun () ->
                  State.leave_lobby
                    ~lobby
                    ~on_ok:(fun () -> run (set_leaving false))
                    ~on_err:(fun msg ->
                      Toast.show ~kind:`Error msg;
                      run (set_leaving false))
                    ())
              ] )
        | Log_out ->
          ( "If you are playing as a guest, you won't be able to log back in to this \
             account. "
          , "Logout"
          , eff State.logout )
      in
      dialog
        ~title:[ N.h3 [ N.text (title way) ] ]
        ~actions:
          [ btn ~on_click:(Effect.Many [ act; close ]) [ N.text action ]
          ; btn ~on_click:close [ N.text "Nevermind" ]
          ]
        [ N.text (warning ^ "Are you sure you want to proceed?") ])
    graph;
  let%arr offered and set_confirming and leaving in
  List.map offered ~f:(fun (way : Session.way_out) ->
    match way with
    (* busy, not disabled: the dialog's close returns the keyboard focus here *)
    | Leave_lobby _ ->
      btn ~busy:leaving ~on_click:(set_confirming (Some way)) [ N.text "Leave Lobby" ]
    | Log_out -> btn ~on_click:(set_confirming (Some way)) [ N.text "Logout" ])
;;

(* The screen under the toolbar. Exactly one is mounted at a time: like the Vue client's
   [v-if] chain, a screen's state (its fields, tabs and open dialogs) lives only while it
   is shown, and it starts afresh on every visit. Decided by the same tests, in the same
   order, as the layout in [app]; [Other] is the loading and connection-problem screens,
   which [app] draws itself. *)
type screen =
  | Other
  | Login
  | Lobby_select
  | Lobby
  | Board

let screen_of (m : State.Model.t) =
  if Option.is_some (D.problem m) || not (D.initialized m)
  then Other
  else if not (D.is_logged_in m)
  then Login
  else if not (D.is_in_lobby m)
  then Lobby_select
  else if not (D.is_game_in_progress m)
  then Lobby
  else Board
;;

(* The board of one game. A game that ends takes the board down with it (see [screen]), so
   the next one starts on the Players tab and its first mission. A cancel and restart that
   reaches this client as one snapshot keeps the board up, though: the game's identity
   (the server stamps each game when it starts) resets it then. As in
   [Transition.different_game], only a change from one stamp to another counts: a game
   whose stamp is unknown is taken for the same game. *)
let board_of_the_game (local_ graph) =
  let game =
    let%arr m = State.value () in
    Option.bind (D.game m) ~f:(fun g -> (Avalon_core.Game.data g).time_created)
  in
  let board, reset = Bonsai.with_model_resetter ~f:Game_board.game_board graph in
  Bonsai.Edge.on_change'
    game
    ~equal:[%equal: string option]
    ~callback:
      (let%arr reset in
       fun previous current ->
         match previous, current with
         | Some (Some _), Some _ -> reset
         | (None | Some None), _ | _, None -> Effect.Ignore)
    graph;
  board
;;

let screen (local_ graph) =
  let screen =
    let%arr m = State.value () in
    screen_of m
  in
  match%sub screen with
  | Other -> Bonsai.return N.none
  | Login -> Ui.reset_on_deactivate Login.user_login graph
  | Lobby_select -> Ui.reset_on_deactivate Lobby.lobby_select graph
  | Lobby -> Ui.reset_on_deactivate Lobby.game_lobby graph
  | Board -> Ui.reset_on_deactivate board_of_the_game graph
;;

let app (local_ graph) =
  let main = screen graph in
  let toolbar = Toolbar.game_toolbar graph in
  let ways_out = ways_out graph in
  (* registers the event modals (start/mission-result/end-game) into the top layer *)
  Modals.modals graph;
  (* The tab title follows the screen, whichever way the model got there (leaving, being
     kicked and logging out included), instead of being set by the one event of connecting
     to a lobby. *)
  Bonsai.Edge.on_change
    (let%arr m = State.value () in
     D.document_title m)
    ~equal:[%equal: string option]
    ~callback:
      (Bonsai.return (function
        | None -> Effect.Ignore
        | Some title -> eff (fun () -> Ffi.set_document_title title)))
    graph;
  let%arr m = State.value ()
  and main
  and toolbar
  and ways_out in
  let content =
    match D.problem m with
    | Some problem ->
      N.main
        ~attrs:[ Ui.container; Ui.center; Ui.fill ]
        [ card
            ~attrs:[ Ui.welcome ]
            [ card_title [ N.text "Connection problem" ]
            ; card_text [ N.text problem.message ]
            ; div
                ~attrs:[ Ui.row; Ui.wrap; Ui.center; Ui.pt_2 ]
                (btn ~on_click:(eff (fun () -> Ffi.reload_page ())) [ N.text "Reload" ]
                 :: ways_out)
            ]
        ]
    | None ->
      (match screen_of m with
       | Other ->
         N.main
           ~attrs:[ Ui.container; Ui.center; Ui.fill ]
           [ {%html|<div *{[ Ui.spinner_lg; Vdom.Attr.create "role" "progressbar"; Vdom.Attr.create "aria-label" "Loading Avalon" ]}></div>|}
           ; div ~attrs:[ Ui.row; Ui.wrap; Ui.center; Ui.mt_4 ] ways_out
           ]
       | Login -> N.main ~attrs:[ Ui.container; Ui.center ] [ main ]
       | Lobby_select | Lobby | Board ->
         {%html|<div>%{toolbar}<main *{[ Ui.container ]}>%{main}</main></div>|})
  in
  {%html|<div *{[ Ui.app ]}>%{content}</div>|}
;;

let run_app () =
  State.init ();
  Bonsai_web.Start.start ~bind_to_element_with_id:"app" app
;;
