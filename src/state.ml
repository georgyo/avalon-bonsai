open! Core
open Js_of_ocaml
open Bonsai_web
open Avalon_core
open Types

(** The reactive store. [Model.t] is an immutable snapshot held in a {!Bonsai.Var};
    Firebase listeners and UI actions push new snapshots into it. This replaces the Vue
    [AvalonGame] + [LobbySubscription] + [GameConfig] objects and the mitt EventBus. *)

module Auth = Firebase.Auth
module Firestore = Firebase.Firestore
module Snapshot = Firebase.Firestore.Document_snapshot

let firebase_config : Firebase.App.options =
  { api_key = "AIzaSyCwhCvO8NbTusBaHmHHnNT7yC0_11UL2RI"
  ; auth_domain = "georgyo-avalon.firebaseapp.com"
  ; database_url = "https://georgyo-avalon-default-rtdb.firebaseio.com"
  ; project_id = "georgyo-avalon"
  ; storage_bucket = "georgyo-avalon.appspot.com"
  ; messaging_sender_id = "1000859874531"
  ; app_id = "1:1000859874531:web:789f785c58c574bff181d6"
  }
;;

module Model = struct
  type modal =
    | No_modal
    | Start_game
    | Mission_result
    | End_game

  type lobby =
    { name : string
    ; connected : bool
    ; data : lobby_data option
    ; role : role_doc option
    ; game : Game.t option
    }

  type t =
    { auth_initialized : bool
    ; problems : Session.Problem.set
    ; confirming_email_error : string option
    ; ignored_email_link : string option
    ; user : user_data option
    ; lobby : lobby option
    ; global_stats : stats option
    ; player_list : string list
    ; selected_roles : String.Set.t
    ; modal : modal
    ; show_role_sheet : bool
    }

  let default_selected_roles =
    String.Set.of_list
      (List.filter_map Avalonlib.roles ~f:(fun r ->
         if r.default_selected then Some r.name else None))
  ;;

  let initial =
    { auth_initialized = false
    ; problems = Session.Problem.none
    ; confirming_email_error = None
    ; ignored_email_link = None
    ; user = None
    ; lobby = None
    ; global_stats = None
    ; player_list = []
    ; selected_roles = default_selected_roles
    ; modal = No_modal
    ; show_role_sheet = false
    }
  ;;
end

(* ---- derived predicates (port of the AvalonGame getters) ---- *)
module Derived = struct
  open Model

  let user_name (m : t) = Option.value_map m.user ~default:"" ~f:(fun u -> u.name)
  let problem (m : t) = Session.Problem.showing m.problems

  let is_in_lobby (m : t) =
    match m.user, m.lobby with
    | Some u, Some l -> Option.is_some u.lobby && l.connected
    | _ -> false
  ;;

  let initialized (m : t) =
    if not m.auth_initialized
    then false
    else (
      match m.user with
      | None -> true
      | Some u -> Option.is_none u.lobby || is_in_lobby m)
  ;;

  let is_logged_in (m : t) = initialized m && Option.is_some m.user

  let admin (m : t) : Types.admin option =
    Option.bind m.lobby ~f:(fun l -> Option.map l.data ~f:(fun d -> d.admin))
  ;;

  let is_admin (m : t) =
    is_in_lobby m
    &&
    match admin m, m.user with
    | Some a, Some u -> String.equal a.uid u.uid
    | _ -> false
  ;;

  let game (m : t) : Game.t option = Option.bind m.lobby ~f:(fun l -> l.game)
  let role (m : t) : role_doc option = Option.bind m.lobby ~f:(fun l -> l.role)

  let is_game_in_progress (m : t) =
    is_in_lobby m
    &&
    match game m, role m with
    | Some g, Some _ -> equal_game_state (Game.state g) Active
    | _ -> false
  ;;

  let selected_role_list (m : t) = Avalonlib.selected_role_names m.selected_roles

  let document_title (m : t) =
    Session.document_title
      ~settled:(Option.is_none (problem m) && initialized m)
      ~user:m.user
      ~lobby:(if is_in_lobby m then Option.map m.lobby ~f:(fun l -> l.name) else None)
  ;;

  let ways_out (m : t) =
    Session.ways_out
      ~problem:(Option.map (problem m) ~f:(fun p -> p.scope))
      ~signed_in:(Option.is_some m.user)
      ~lobby:
        (match m.lobby with
         | Some l -> Some l.name
         | None -> Option.bind m.user ~f:(fun u -> u.lobby))
  ;;
end

(* ---- the Var and basic accessors ---- *)
module Var = Bonsai.Expert.Var

let var = Var.create Model.initial
let model () = Var.get var
let value () = Var.value var
let set m = Var.set var m
let update ~f = Var.update var ~f
let update_lobby ~f = update ~f:(fun m -> { m with Model.lobby = Option.map m.lobby ~f })

(* ---- connection problems (see [Session.Problem]) ---- *)
let report_problem scope ~provisional message =
  update ~f:(fun m ->
    { m with
      problems = Session.Problem.report m.problems { scope; message; provisional }
    })
;;

let clear_problem scope =
  update ~f:(fun m -> { m with problems = Session.Problem.clear m.problems scope })
;;

(* ---- the Firebase service handles ---- *)

(* Mirroring the modular SDK, the bindings hold no global state: [init] initializes the
   app and derives the Auth/Firestore handles once, and everything below threads them into
   each call explicitly. *)
let services : (Auth.t * Firestore.t) option ref = ref None

let auth () =
  match !services with
  | Some (auth, _) -> auth
  | None -> failwith "Firebase services are not initialized (State.init has not run)"
;;

let firestore () =
  match !services with
  | Some (_, db) -> db
  | None -> failwith "Firebase services are not initialized (State.init has not run)"
;;

(* Who is signed in, to tell whether a response still belongs to whoever is. *)
let current_uid () = Option.map (Auth.current_user (auth ())) ~f:Auth.User.uid

(* ---- /login ---- *)

(* The uid whose user doc is known to exist on the server: /login has succeeded for it, or
   the doc has been seen. /login is what creates the doc, and creating or joining a lobby
   is refused without one ("No such user"). *)
let logged_in_uid : string option ref = ref None

let login ?(on_ok = fun () -> ()) ~on_err (user : Auth.User.t) =
  let uid = Auth.User.uid user in
  Api.login
    ~auth:(auth ())
    (Auth.User.email user)
    ~on_ok:(fun _ ->
      logged_in_uid := Some uid;
      on_ok ())
    ~on_err
;;

(* Run [k] with the signed-in user's doc in place, as far as the client can see to that.
   The /login sent at sign-in may have failed — the server briefly unreachable — and
   nothing else sends it again, so a first-time player would be refused every lobby until
   they reloaded. A retry that fails still runs [k]: the action reports its own error, and
   whatever its caller is showing meanwhile gets cleared either way. *)
let ensure_login k =
  match Auth.current_user (auth ()) with
  | Some user
    when not ([%equal: string option] !logged_in_uid (Some (Auth.User.uid user))) ->
    login user ~on_ok:k ~on_err:(fun (_ : string) -> k ())
  | Some _ | None -> k ()
;;

(* ---- subscription bookkeeping ---- *)
let user_doc_unsub : (unit -> unit) option ref = ref None

let unsubscribe_user_doc () =
  (match !user_doc_unsub with
   | Some u ->
     u ();
     user_doc_unsub := None
   | None -> ());
  (* With the listener gone, so is whatever was wrong with it: the user is signed out, or
     the next one gets a listener of their own. *)
  clear_problem Profile
;;

let lobby_unsubs : (unit -> unit) list ref = ref []

(* The lobby the player has asked to leave, while the POST /leaveLobby is in flight. *)
let leaving : string option ref = ref None

let lobby_name () =
  match (model ()).lobby with
  | Some l -> l.name
  | None -> ""
;;

let user_name_str () = Derived.user_name (model ())
let cur_game () : Game.t option = Derived.game (model ())

(* ---- player list / role config (port of GameConfig) ---- *)
let update_player_list ~(users : (string * lobby_user) list) ~notify (m : Model.t)
  : Model.t
  =
  let player_list, changes =
    Transition.merge_player_list
      ~current:m.player_list
      ~users:(List.map users ~f:(fun (_, u) -> u.name))
  in
  if notify
  then
    List.iter changes ~f:(function
      | Transition.Left name -> Toast.show (name ^ " left the lobby")
      | Transition.Joined name -> Toast.show (name ^ " joined the lobby"));
  { m with player_list }
;;

let update_roles ~roles (m : Model.t) : Model.t =
  { m with selected_roles = String.Set.of_list roles }
;;

(* Take over the seating of the lobby's latest game, as [update_roles] takes over its
   roles. The list is local, and [update_player_list] only ever merges the roster into it,
   so without this only the admin who arranged the seating holds it, and only until they
   reload or hand over: everybody else — the next admin included — has the roster's key
   order, and the next game would silently be seated by that. *)
let update_seating ~(game : game_data) (m : Model.t) : Model.t =
  { m with player_list = Transition.seat_like ~last:game.players m.player_list }
;;

(* Take over the configuration of [game], the lobby's latest game: the roles it was played
   with, if any, and its seating. *)
let adopt_game ~(game : game_data) (m : Model.t) : Model.t =
  let m = if List.is_empty game.roles then m else update_roles ~roles:game.roles m in
  update_seating ~game m
;;

(* ---- lobby subscription lifecycle ---- *)
let stop_lobby () =
  List.iter !lobby_unsubs ~f:(fun u -> u ());
  lobby_unsubs := []
;;

let unsubscribe_from_lobby () =
  stop_lobby ();
  (* Also reset lobby-scoped transient state so a later join starts clean: a surviving
     [player_list] would make [update_player_list] merge the new lobby's roster against
     the old lobby's order, and that order is what [start_game] sends as seating. Its
     connection problem goes with it, dead listener or not: whatever comes next — the
     lobby picker, another lobby, the login screen — has nothing to do with it. *)
  update ~f:(fun m ->
    { m with
      lobby = None
    ; problems = Session.Problem.clear m.problems Lobby
    ; player_list = []
    ; selected_roles = Model.default_selected_roles
    ; modal = Model.No_modal
    ; show_role_sheet = false
    })
;;

(* Exception barrier for Firebase snapshot/get callbacks: the Parse functions raise on
   type-malformed remote data — a missing required sub-object, a string, number or array
   field holding some other type, or a map read with [Ffi.keys] that is not an object
   (booleans are read by truthiness and never raise, and a primitive in place of a
   sub-object reads as one with every field at its default) — and an exception escaping
   into the Firebase observer kills the listener silently. Log it and tell the user
   instead. *)
let on_callback_exn exn =
  Console.console##error (Js.string (Exn.to_string exn));
  Toast.show ~kind:`Error "Received malformed data from the server"
;;

(* A snapshot listener's error is terminal ("No further callbacks will occur"): the
   listener will never fire again, so a passing toast — or silence — would leave a screen
   that looks live but can never progress. Log the cause and put up the same persistent
   reload screen as for a Firebase-load failure. Not once signed out, though: signing out
   makes Firestore re-listen unauthenticated, [on_auth_state_changed] drops the listeners
   anyway, and the login screen has no use for the card. *)
let listener_lost ~what scope message (e : Firebase.Error.t) =
  Console.console##error
    (Js.string
       (sprintf
          "%s listener failed: %s: %s"
          what
          (Firebase.Error.code e)
          (Firebase.Error.message e)));
  if Option.is_some (Auth.current_user (auth ()))
  then report_problem scope ~provisional:false message
;;

let role_doc_updated snap =
  try
    let rd =
      match Snapshot.data snap with
      | Some d -> Parse.role_doc d
      | None -> None
    in
    update_lobby ~f:(fun l -> { l with role = rd })
  with
  | exn -> on_callback_exn exn
;;

let lobby_doc_updated snap =
  try
    let m = model () in
    match m.lobby with
    | None -> ()
    | Some lob ->
      (match Snapshot.data snap with
       | None when Snapshot.from_cache snap ->
         (* A cache-sourced [exists = false] snapshot only means the doc isn't in the
            local cache while the backend is unreachable — not that the lobby was deleted.
            Running the deletion recovery here would tear down a live lobby. Keep the
            listener: either the server snapshot arrives, or the connect watchdog in
            [subscribe_to_lobby] says that it is taking too long. *)
         ()
       | None ->
         (* Lobby deleted server-side. Besides tearing down the listeners, clear the local
            user's lobby pointer — otherwise [Derived.initialized] stays false and the app
            hangs on the loading screen with no further snapshot to save it — and ask the
            server to drop the stale pointer from the user doc too. That has to go through
            /login: it deletes the pointer transactionally when the lobby doc is gone,
            whereas /leave rejects with 404 before touching the user doc.

            Unless this is the player's own leave: the last one out deletes the lobby, and
            the leave drops the pointer itself. Nothing to tell them either. *)
         let by_request = [%equal: string option] !leaving (Some lob.name) in
         unsubscribe_from_lobby ();
         update ~f:(fun m ->
           { m with user = Option.map m.user ~f:(fun u -> { u with lobby = None }) });
         if not by_request
         then (
           (match Auth.current_user (auth ()) with
            | Some u ->
              Api.login
                ~auth:(auth ())
                ~on_ok:ignore
                ~on_err:(fun _ ->
                  Toast.show ~kind:`Error "Couldn't clear your old lobby — try reloading.")
                (Auth.User.email u)
            | None -> ());
           Toast.show (sprintf "Lobby %s no longer exists" lob.name))
       | Some snap_data ->
         let new_data = Parse.lobby_data snap_data in
         let game = Game.create new_data.game in
         let old_data = lob.data in
         let base =
           { m with
             Model.lobby = Some { lob with data = Some new_data; game = Some game }
           }
         in
         let connected_case (m : Model.t) =
           let m =
             { m with
               Model.lobby = Option.map m.lobby ~f:(fun l -> { l with connected = true })
             }
           in
           let m = update_player_list ~users:new_data.users ~notify:false m in
           adopt_game ~game:new_data.game m
         in
         let final =
           match old_data with
           | None -> connected_case base
           | Some old ->
             (* [Transition.detect] decides what happened; this only acts on it, in the
                order given. *)
             List.fold
               (Transition.detect ~old ~new_:new_data)
               ~init:base
               ~f:(fun (m : Model.t) (event : Transition.event) ->
                 let m =
                   if Transition.adopts_game event
                   then adopt_game ~game:new_data.game m
                   else m
                 in
                 match event with
                 | New_admin admin ->
                   let is_admin =
                     match m.user with
                     | Some u -> String.equal u.uid admin.uid
                     | None -> false
                   in
                   Toast.show
                     (if is_admin
                      then "You are now lobby administrator"
                      else sprintf "%s became lobby administrator" admin.name);
                   m
                 | Users_changed ->
                   update_player_list ~users:new_data.users ~notify:true m
                 | Game_started ->
                   (* Also close the role sheet: a restart seen in one step skips the game
                      end that would have closed it, and it must not show the new secret
                      role under the dialog that asks whether the player is ready to see
                      it. *)
                   { m with modal = Start_game; show_role_sheet = false }
                 | Game_ended -> { m with modal = End_game; show_role_sheet = false }
                 | Mission_result -> { m with modal = Model.Mission_result }
                 | Proposal_rejected proposer ->
                   Toast.show (sprintf "%s's team rejected" proposer);
                   m
                 | Proposal_approved proposer ->
                   Toast.show (sprintf "%s's team approved" proposer);
                   m
                 | Team_proposed proposer ->
                   Toast.show (sprintf "%s has proposed a team" proposer);
                   m)
         in
         (* The lobby is on screen (again), so whatever the connect watchdog reported is
            over. Only a listener that is alive can get here: a dead one delivers nothing,
            and its problem is not one that heals. *)
         set { final with problems = Session.Problem.heal final.problems Lobby })
  with
  | exn -> on_callback_exn exn
;;

(* Grace period before a connect watchdog intervenes: comfortably above Firestore's
   initial-listen latency and its early reconnect backoff steps (avoiding false
   positives), while still bounding how long the spinner can show unexplained. *)
let connect_grace_ms = 15_000.

(* How long the watchdog then gives its [get_doc] to settle. *)
let connect_get_doc_deadline_ms = 10_000.

(* Connect watchdog for a document listener, armed as the listener is registered; returns
   its cancel function, for the listener's teardown.

   The REST calls and the Firestore listen stream are independent transports, so a
   successful sign-in or create/join can be followed by a listen stream that stalls, or is
   out of reach, before delivering the first snapshot — leaving the spinner up, with no
   error callback ever firing and nothing to retry. If the caller is [still_waiting] for
   that snapshot after the grace period, ask for the document with a one-shot [get_doc]
   and feed it to [on_snapshot], the listener's own handler; failing that, [on_give_up]
   reports the wait.

   [get_doc] is no second line to the server: it joins the listener's query on the same
   listen stream (see its doc). What it adds is that it settles where the listener stays
   silent. It resolves on a server-confirmed missing document — for which the listener,
   having already delivered a cache-sourced miss, raises no second event — and it rejects
   at once when Firestore knows that it is offline. While Firestore still takes a stalled
   stream for a live one it does not settle either, which is what the deadline is for.

   Giving up is not final. The listener stays registered and Firestore reconnects on its
   own, so [on_give_up] is to report a provisional problem, and the snapshot that does
   arrive is to take it down again.

   On the happy path the first snapshot ends the wait within milliseconds and the timers'
   guards no-op. The [get_doc] round trip is not cancelable, so its callbacks re-check
   [waiting] at resolution time: by then the subscription may have been torn down (a stale
   snapshot must not reach a handler that now serves another lobby) or the listener may
   have delivered (an older snapshot could regress data and replay toasts). *)
let connect_watchdog doc_ref ~still_waiting ~on_snapshot ~on_give_up : unit -> unit =
  let live = ref true in
  let waiting () = !live && still_waiting () in
  let give_up () = if waiting () then on_give_up () in
  let cancel_deadline = ref (fun () -> ()) in
  let cancel_grace =
    Ffi.set_timeout ~ms:connect_grace_ms (fun () ->
      if waiting ()
      then (
        cancel_deadline := Ffi.set_timeout ~ms:connect_get_doc_deadline_ms give_up;
        Firestore.get_doc
          doc_ref
          ~on_ok:(fun snap -> if waiting () then on_snapshot snap)
          ~on_err:(fun _ -> give_up ())))
  in
  fun () ->
    live := false;
    cancel_grace ();
    !cancel_deadline ()
;;

let subscribe_to_lobby name =
  let m = model () in
  match m.lobby, m.user with
  | Some _, _ ->
    (* Already subscribed: the user doc and the create/join response both lead here. *)
    ()
  | None, None ->
    (* Nobody to subscribe for. Both callers have a user — the user doc has just set it,
       and creating or joining takes the lobby picker — unless a create/join response
       comes in after a sign-out, or after signing back in and before the user doc has
       loaded. Subscribing then would leave a lobby without its role listener, which the
       user doc, finding the lobby subscribed, would not add; let the user doc do the
       subscribing instead. *)
    ()
  | None, Some user ->
    set
      { m with
        lobby = Some { name; connected = false; data = None; role = None; game = None }
      };
    let lobby_ref = Firestore.doc (firestore ()) [ "lobbies"; name ] in
    let u1 =
      Firestore.on_snapshot
        lobby_ref
        ~on_next:lobby_doc_updated
        ~on_error:
          (listener_lost
             ~what:"lobby"
             Lobby
             "Lost connection to the lobby. Please reload.")
    in
    (* The role doc lives at lobbies/<name>/roles/<uid>. With an empty uid there is no
       such doc, and an empty path segment makes Firestore's [doc] throw synchronously —
       so only register the role listener when the uid is not empty. *)
    let role_unsubs =
      if String.is_empty user.uid
      then []
      else
        [ Firestore.on_snapshot
            (Firestore.doc (firestore ()) [ "lobbies"; name; "roles"; user.uid ])
            ~on_next:role_doc_updated
              (* Without its role doc the player would be left on the lobby screen when a
                 game starts, with everybody else waiting on them. *)
            ~on_error:
              (listener_lost
                 ~what:"role"
                 Lobby
                 "Lost connection to the lobby. Please reload.")
        ]
    in
    (* Until the first lobby snapshot has been taken in, [connected] is false and the
       spinner is up: see [connect_watchdog]. Teardown cancels it via [lobby_unsubs]. *)
    let cancel_watchdog =
      connect_watchdog
        lobby_ref
        ~still_waiting:(fun () ->
          match (model ()).lobby with
          | Some l -> String.equal l.name name && not l.connected
          | None -> false)
        ~on_snapshot:lobby_doc_updated
        ~on_give_up:(fun () ->
          report_problem
            Lobby
            ~provisional:true
            "Couldn't connect to the lobby. Still trying — check your connection.")
    in
    lobby_unsubs := cancel_watchdog :: u1 :: role_unsubs
;;

(* ---- user doc + auth ---- *)

(* A minimal user_data built straight from the auth record, used instead of the Firestore
   user doc while that doesn't exist yet. Its name is what the lobby picker's name field
   starts with, so there is no placeholder such as "Anonymous": the server, taking only
   capital letters, would refuse it. *)
let synthetic_user () : user_data option =
  Option.map
    (Auth.current_user (auth ()))
    ~f:(fun au ->
      { uid = Auth.User.uid au
      ; name = Option.value (Auth.User.display_name au) ~default:""
      ; email = Auth.User.email au
      ; lobby = None
      ; stats = None
      })
;;

(* Take in a user-doc snapshot. [true] once it has settled who the player is — until one
   has, the loading screen stays up, and [on_auth_state_changed]'s watchdog with it. *)
let user_doc_updated snap =
  try
    match Snapshot.data snap with
    | None when Snapshot.from_cache snap ->
      (* As for the lobby: a cache-sourced miss only says that the doc is not in the local
         cache (after a reload it never is) while the backend is out of reach. Taking it
         for a player with no doc yet would put a seated player on the lobby picker with
         no name and no stats — and a Logout button that, for a guest, throws their seat
         and their account away for good. *)
      false
    | None ->
      update ~f:(fun m -> { m with auth_initialized = true; user = synthetic_user () });
      true
    | Some d ->
      let u = Parse.user_data d in
      logged_in_uid := Some u.uid;
      update ~f:(fun m -> { m with auth_initialized = true; user = Some u });
      let m = model () in
      (match
         Session.follow_pointer
           ~pointer:u.lobby
           ~subscribed:(Option.map m.lobby ~f:(fun l -> l.name))
           ~leaving:!leaving
       with
       | Stay -> ()
       | Subscribe lobby -> subscribe_to_lobby lobby
       | Dropped { lobby; by_request } ->
         unsubscribe_from_lobby ();
         if not by_request
         then Toast.show (sprintf "You've been disconnected from %s" lobby)
       | Moved lobby ->
         unsubscribe_from_lobby ();
         subscribe_to_lobby lobby);
      true
  with
  | exn ->
    on_callback_exn exn;
    false
;;

(* Listen to the signed-in [user]'s doc; returns the teardown.

   Until a snapshot has settled who the player is, the loading screen is up: on a reload
   with the backend out of reach, the listener only has a cache-sourced miss to offer,
   which [user_doc_updated] does not take for an answer. [connect_watchdog] bounds that
   wait. It also gets the answer the listener never gives when, having delivered that
   miss, it learns from the server that there is no doc indeed — a first-time player,
   until /login has created it. *)
let listen_to_user_doc user =
  let user_ref = Firestore.doc (firestore ()) [ "users"; Auth.User.uid user ] in
  let settled = ref false in
  let on_snapshot snap =
    if user_doc_updated snap
    then (
      settled := true;
      update ~f:(fun m -> { m with problems = Session.Problem.heal m.problems Profile }))
  in
  let unsub =
    Firestore.on_snapshot
      user_ref
      ~on_next:on_snapshot
        (* No falling back to a minimal user from auth here: with no listener to ever
           deliver the lobby pointer, the lobby picker that would render leads nowhere —
           and shown in place of a lobby, it would look as if the player had been thrown
           out of their game. *)
      ~on_error:(fun e ->
        settled := true;
        listener_lost ~what:"user" Profile "Couldn't load your profile. Please reload." e)
  in
  let cancel_watchdog =
    connect_watchdog
      user_ref
      ~still_waiting:(fun () -> not !settled)
      ~on_snapshot
      ~on_give_up:(fun () ->
        report_problem
          Profile
          ~provisional:true
          "Couldn't load your profile. Still trying — check your connection.")
  in
  fun () ->
    cancel_watchdog ();
    unsub ()
;;

(* A sign-in with the email link in the URL is under way: the sign-in it makes is the
   link's, not a session that ignores it. *)
let email_link_in_flight = ref false

(* The email of a sign-in link in the URL that a session already signed in as somebody
   else leaves unused. It is not used behind their back: the client cannot tell yet
   whether that session holds a seat in a game. *)
let ignored_email_link (user : Auth.User.t) =
  match Ffi.url_get_param "confirmEmail", Ffi.url_get_param "oobCode" with
  | Some email, Some _
    when (not !email_link_in_flight)
         && not (Option.exists (Auth.User.email user) ~f:(String.Caseless.equal email)) ->
    Some email
  | _ -> None
;;

let on_auth_state_changed (user : Auth.User.t option) =
  match user with
  | None ->
    (match Ffi.url_get_param "confirmEmail" with
     | Some email ->
       email_link_in_flight := true;
       Auth.sign_in_with_email_link
         (auth ())
         ~email
         ~link:(Ffi.window_href ())
         ~on_ok:(fun () ->
           email_link_in_flight := false;
           update ~f:(fun m -> { m with confirming_email_error = None });
           Ffi.replace_state_to_pathname ())
         ~on_err:(fun e ->
           email_link_in_flight := false;
           let message = Email_auth.error_message e in
           update ~f:(fun m ->
             { m with confirming_email_error = Some message; auth_initialized = true });
           Ffi.replace_state_to_pathname ())
     | None -> update ~f:(fun m -> { m with auth_initialized = true }));
    update ~f:(fun m -> { m with ignored_email_link = None });
    unsubscribe_user_doc ();
    (* Tear down lobby listeners too: they must not keep running unauthenticated, and
       [subscribe_to_lobby] refuses to resubscribe on a later re-login while [m.lobby] is
       still [Some]. *)
    unsubscribe_from_lobby ();
    update ~f:(fun m -> { m with user = None })
  | Some user ->
    (* Defensive: drop any previous user-doc listener before registering a new one, so a
       Some -> Some auth transition can't leak a listener that keeps clobbering
       [Model.user] with the old uid's doc (same teardown the lobby listeners get). *)
    unsubscribe_user_doc ();
    (* Likewise tear down any previous user's lobby subscriptions: on a direct Some ->
       Some switch into the same lobby, [user_doc_updated]'s lobby match takes the
       no-change branch and would keep the role listener bound to the old uid
       (lobbies/<name>/roles/<old-uid>). Clearing [Model.lobby] here makes the new user's
       first snapshot resubscribe with the new uid. No-op on a fresh sign-in. *)
    unsubscribe_from_lobby ();
    (* Until the new user's doc has settled who they are, it is the loading screen: not
       the login screen they signed in from, which would sit there unchanged for as long
       as the doc takes, nor their predecessor's lobby picker — nor, on it, their
       predecessor's lobby to leave.

       Whatever went wrong with a sign-in link is over now that somebody is signed in: it
       must not greet them on the login screen once they log out. A link this session
       leaves unused, though, they are told about. *)
    let ignored_email_link = ignored_email_link user in
    update ~f:(fun m ->
      { m with
        user = None
      ; auth_initialized = false
      ; confirming_email_error = None
      ; ignored_email_link
      });
    (* Call login unconditionally (even for anonymous users with no email) so the server
       creates the user doc; otherwise createLobby fails with "No such user". Should it
       fail, [ensure_login] has another go when it matters. *)
    login user ~on_err:(fun _ ->
      Toast.show
        ~kind:`Error
        "Couldn't reach the game server. Some actions may fail — try reloading.");
    user_doc_unsub := Some (listen_to_user_doc user);
    Firestore.get_doc
      (Firestore.doc (firestore ()) [ "stats"; "global" ])
      ~on_ok:(fun snap ->
        try
          match Snapshot.data snap with
          | Some d -> update ~f:(fun m -> { m with global_stats = Some (Parse.stats d) })
          | None -> ()
        with
        | exn -> on_callback_exn exn)
      ~on_err:(fun _ -> ());
    Ffi.replace_state_to_pathname ()
;;

let init () =
  (* The Firebase SDK is a vendored bundle embedded ahead of the OCaml code in the page
     bundle; [on_ready] just snapshots [globalThis.__fb] before running the setup. *)
  Firebase.on_ready
    ~on_error:(fun () ->
      report_problem
        App
        ~provisional:false
        "Firebase failed to initialize (the embedded Firebase bundle did not run). Try a \
         hard reload; if it persists this is a build problem.")
    (fun () ->
      let app = Firebase.App.initialize_app firebase_config in
      services := Some (Auth.get_auth app, Firestore.get_firestore app);
      ignore
        (Auth.on_auth_state_changed (auth ()) (fun user -> on_auth_state_changed user)
         : unit -> unit))
;;

(* ---- actions invoked by the UI ---- *)
let noop_ok () = ()
let noop_err (_ : string) = ()

(* Default error handler for fire-and-observe actions whose callers don't show an inline
   error: surface the failure as a toast rather than silently dropping it. *)
let toast_err (msg : string) = Toast.show ~kind:`Error msg

(* A 2xx response whose body isn't the expected JSON (Api hands us an empty object when
   the body fails to parse) has no usable "lobby" field — nor has one where it is not a
   string, which the reader rejects by raising. Subscribing with the resulting empty
   string would make the Firestore [doc] call throw. Treat it as an error instead. *)
let subscribe_from_response json ~on_ok ~on_err =
  let lobby =
    try Ffi.field_string json "lobby" with
    | _ -> ""
  in
  if String.is_empty lobby
  then on_err "Unexpected response from the game server"
  else (
    subscribe_to_lobby lobby;
    on_ok ())
;;

(* Creating and joining both answer with the lobby to subscribe to. That answer belongs to
   whoever asked: once they have signed out, or someone else has signed in, it is dropped.
   Subscribing regardless would put a lobby — and then, its listener being refused or
   never connecting, a connection problem — in front of the login screen, or leave the
   next player on their lobby picker under the toolbar of a lobby they are not in. Whoever
   is signed in by then is taken to their lobby by their own user doc.

   A dropped answer, error or not, still reports [on_ok]: the lobby picker is one
   component across sign-outs, and its button would otherwise keep spinning, or its form
   show the error, for the next player. *)
let enter_lobby ~on_ok ~on_err request =
  let requester = current_uid () in
  let stale () = not ([%equal: string option] requester (current_uid ())) in
  ensure_login (fun () ->
    (* [request] goes out as whoever is signed in by now, which must not be someone who
       never asked for a lobby. *)
    if stale ()
    then on_ok ()
    else
      request
        ~on_ok:(fun json ->
          if stale () then on_ok () else subscribe_from_response json ~on_ok ~on_err)
        ~on_err:(fun msg -> if stale () then on_ok () else on_err msg))
;;

let create_lobby ?(on_ok = noop_ok) ?(on_err = toast_err) ~name () =
  enter_lobby ~on_ok ~on_err (Api.create_lobby ~auth:(auth ()) ~name)
;;

let join_lobby ?(on_ok = noop_ok) ?(on_err = toast_err) ~name ~lobby () =
  enter_lobby ~on_ok ~on_err (Api.join_lobby ~auth:(auth ()) ~name ~lobby)
;;

(* The response and the snapshots that the leave causes arrive in either order. Whichever
   comes first takes the player to the lobby picker, quietly: the user-doc snapshot is
   told by [leaving] that this drop was asked for, and the response drops the local
   pointer along with the subscription — the server has dropped its own — where waiting
   for the snapshot to do it would put the loading spinner up in between. *)
let leave_lobby ?(on_ok = noop_ok) ?(on_err = toast_err) ?(lobby = lobby_name ()) () =
  let name = lobby in
  let requester = current_uid () in
  let settled () = if [%equal: string option] !leaving (Some name) then leaving := None in
  leaving := Some name;
  Api.leave_lobby
    ~auth:(auth ())
    ~lobby:name
    ~on_ok:(fun _ ->
      settled ();
      (* Only for who asked, and only if they are still where they asked to leave from:
         the response may find another account signed in, or the player in another lobby. *)
      if [%equal: string option] requester (current_uid ())
      then (
        (match (model ()).lobby with
         | Some l when String.equal l.name name -> unsubscribe_from_lobby ()
         | Some _ | None -> ());
        update ~f:(fun m ->
          { m with
            user =
              Option.map m.user ~f:(fun u ->
                if [%equal: string option] u.lobby (Some name)
                then { u with lobby = None }
                else u)
          }));
      on_ok ())
    ~on_err:(fun msg ->
      settled ();
      on_err msg)
    ()
;;

let kick_player ?(on_ok = noop_ok) ?(on_err = toast_err) name =
  Api.kick_player
    ~auth:(auth ())
    ~lobby:(lobby_name ())
    ~name
    ~on_ok:(fun _ -> on_ok ())
    ~on_err
    ()
;;

let cancel_game ?(on_ok = noop_ok) ?(on_err = toast_err) () =
  Api.cancel_game
    ~auth:(auth ())
    ~lobby:(lobby_name ())
    ~name:(user_name_str ())
    ~on_ok:(fun _ -> on_ok ())
    ~on_err
    ()
;;

(* The in-game actions (vote_team / propose_team / do_mission) all target the current
   game's mission and proposal indices in the current lobby; [with_game] extracts those
   and applies [f]. When there is no current game — e.g. a stale click racing the game-end
   snapshot — the action is deliberately a silent no-op: there is nothing valid to send
   and nothing useful to tell the user. *)
let with_game f =
  match cur_game () with
  | None -> ()
  | Some g ->
    f
      ~lobby:(lobby_name ())
      ~name:(user_name_str ())
      ~mission:g.current_mission_idx
      ~proposal:g.current_proposal_idx
      ()
;;

let vote_team ?(on_ok = noop_ok) ?(on_err = toast_err) vote =
  with_game (Api.vote_team ~auth:(auth ()) ~vote ~on_ok:(fun _ -> on_ok ()) ~on_err)
;;

let start_game ?(on_ok = noop_ok) ?(on_err = toast_err) ~in_game_log () =
  let m = model () in
  Api.start_game
    ~auth:(auth ())
    ~lobby:(lobby_name ())
    ~player_list:m.player_list
    ~roles:(Derived.selected_role_list m)
    ~in_game_log
    ~on_ok:(fun _ -> on_ok ())
    ~on_err
    ()
;;

let propose_team ?(on_ok = noop_ok) ?(on_err = toast_err) team =
  with_game (Api.propose_team ~auth:(auth ()) ~team ~on_ok:(fun _ -> on_ok ()) ~on_err)
;;

let do_mission ?(on_ok = noop_ok) ?(on_err = toast_err) vote =
  with_game (Api.do_mission ~auth:(auth ()) ~vote ~on_ok:(fun _ -> on_ok ()) ~on_err)
;;

let assassinate ?(on_ok = noop_ok) ?(on_err = toast_err) target =
  Api.assassinate
    ~auth:(auth ())
    ~lobby:(lobby_name ())
    ~name:(user_name_str ())
    ~target
    ~on_ok:(fun _ -> on_ok ())
    ~on_err
    ()
;;

let logout () =
  Auth.sign_out
    ~on_error:(fun e ->
      Toast.show ~kind:`Error ("Logout failed: " ^ Email_auth.error_message e))
    (auth ())
;;

let sign_in_anonymously ?(on_ok = noop_ok) ?(on_err = noop_err) () =
  Auth.sign_in_anonymously (auth ()) ~on_ok ~on_err:(fun e ->
    on_err (Email_auth.error_message e))
;;

(* ---- UI-only state setters ---- *)
let set_player_list list = update ~f:(fun m -> { m with player_list = list })

(* On the list as it is now, not as it was rendered: a roster snapshot can land between
   the render and the click, and writing back the rendered list would drop whoever it
   added. *)
let move_player ~name ~dir =
  update ~f:(fun m ->
    { m with player_list = Util.move_adjacent m.player_list ~name ~dir })
;;

let toggle_role ~name ~selected =
  update ~f:(fun m ->
    let selected_roles =
      if selected then Set.add m.selected_roles name else Set.remove m.selected_roles name
    in
    { m with selected_roles })
;;

let clear_confirming_email_error () =
  update ~f:(fun m -> { m with confirming_email_error = None })
;;

let dismiss_ignored_email_link () =
  update ~f:(fun m -> { m with ignored_email_link = None })
;;

let set_modal modal = update ~f:(fun m -> { m with modal })
let set_show_role_sheet b = update ~f:(fun m -> { m with show_role_sheet = b })

(* ---- test-only seam ---- *)

(* Used only by the offline scene harness ([harness/]), which is a separate executable:
   the deployed bundle never calls this. See the mli. *)
module For_testing = struct
  let initial = Model.initial
  let set_model = set
end
