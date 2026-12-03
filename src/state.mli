open! Core
open Avalon_core
open Types

(** The application store: an immutable {!Model.t} snapshot in a single
    [Bonsai.Expert.Var], updated imperatively by the Firebase listeners, plus the derived
    predicates and the UI-invoked actions. Internals (the Var, the Firebase subscription
    bookkeeping) are private; what a new lobby snapshot means for the players is decided
    by the pure {!Avalon_core.Transition}, which this module only acts on. *)

module Model : sig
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
    (** What stands between the player and a live screen; see {!Derived.problem}. *)
    ; confirming_email_error : string option
    ; ignored_email_link : string option
    (** The email of a sign-in link that was opened while somebody else was signed in, and
        so not used. *)
    ; user : user_data option
    ; lobby : lobby option
    ; global_stats : stats option
    ; player_list : string list
    ; selected_roles : String.Set.t
    ; modal : modal
    ; show_role_sheet : bool
    }
end

(** Derived predicates (port of the AvalonGame getters). *)
module Derived : sig
  open Model

  val user_name : t -> string

  (** The connection problem to show instead of the app, if one stands. *)
  val problem : t -> Session.Problem.t option

  val is_in_lobby : t -> bool
  val initialized : t -> bool
  val is_logged_in : t -> bool
  val admin : t -> Types.admin option
  val is_admin : t -> bool
  val game : t -> Game.t option
  val role : t -> role_doc option
  val is_game_in_progress : t -> bool

  (** The browser-tab title for the screen the model puts up, or [None] to leave the title
      as it is; see {!Avalon_core.Session.document_title}. *)
  val document_title : t -> string option

  (** The ways off the connection-problem screen, or else the loading screen, besides
      reloading; see {!Avalon_core.Session.ways_out}. *)
  val ways_out : t -> Session.way_out list
end

(** The current model snapshot. *)
val model : unit -> Model.t

(** The model as a Bonsai value driving the UI. *)
val value : unit -> Model.t Bonsai.t

(** Wire up Firebase auth + initial listeners. Call once at startup: initializes the
    Firebase app and derives the Auth/Firestore service handles that all actions below
    thread into the SDK. *)
val init : unit -> unit

(** The Auth service handle created by {!init}, for callers that talk to Firebase auth
    directly (e.g. [Email_auth]). Raises if [init] has not run. *)
val auth : unit -> Firebase.Auth.t

(* Actions invoked by the UI. [on_ok] defaults to a no-op; [on_err] defaults to showing
   the server's message as a toast (except [sign_in_anonymously], whose caller renders the
   error inline). *)
val create_lobby
  :  ?on_ok:(unit -> unit)
  -> ?on_err:(string -> unit)
  -> name:string
  -> unit
  -> unit

val join_lobby
  :  ?on_ok:(unit -> unit)
  -> ?on_err:(string -> unit)
  -> name:string
  -> lobby:string
  -> unit
  -> unit

(** Leave [lobby], by default the one subscribed to. [on_ok] runs once the server has
    answered and the player has been taken out of the lobby; [on_err] (by default an error
    toast) gets the server's message. *)
val leave_lobby
  :  ?on_ok:(unit -> unit)
  -> ?on_err:(string -> unit)
  -> ?lobby:string
  -> unit
  -> unit

val kick_player : ?on_ok:(unit -> unit) -> ?on_err:(string -> unit) -> string -> unit
val cancel_game : ?on_ok:(unit -> unit) -> ?on_err:(string -> unit) -> unit -> unit
val vote_team : ?on_ok:(unit -> unit) -> ?on_err:(string -> unit) -> bool -> unit

val start_game
  :  ?on_ok:(unit -> unit)
  -> ?on_err:(string -> unit)
  -> in_game_log:bool
  -> unit
  -> unit

val propose_team
  :  ?on_ok:(unit -> unit)
  -> ?on_err:(string -> unit)
  -> string list
  -> unit

val do_mission : ?on_ok:(unit -> unit) -> ?on_err:(string -> unit) -> bool -> unit
val assassinate : ?on_ok:(unit -> unit) -> ?on_err:(string -> unit) -> string -> unit
val logout : unit -> unit

val sign_in_anonymously
  :  ?on_ok:(unit -> unit)
  -> ?on_err:(string -> unit)
  -> unit
  -> unit

(** Take down the error of a refused sign-in link (see [Model.confirming_email_error]), as
    a new sign-in attempt starts. *)
val clear_confirming_email_error : unit -> unit

(** Take down the notice of a sign-in link left unused (see [Model.ignored_email_link]). *)
val dismiss_ignored_email_link : unit -> unit

val toggle_role : name:string -> selected:bool -> unit
val set_modal : Model.modal -> unit
val set_show_role_sheet : bool -> unit
val set_player_list : string list -> unit

(** Swap the player [name] with their neighbour in the seating order (see
    {!Avalon_core.Util.move_adjacent}); nothing if they are no longer seated. *)
val move_player : name:string -> dir:[ `Up | `Down ] -> unit

(** Test-only seam for the offline scene harness ([harness/], see tests/e2e/README.md),
    which mounts the real UI on fabricated models instead of Firebase snapshots. Nothing
    in the application may use it: outside a test the model is written only by the
    listeners and actions above. *)
module For_testing : sig
  (** The model at startup, before any Firebase callback: the base every fabricated model
      is derived from, so fixtures pick up the default role selection and any field added
      to {!Model.t} later. *)
  val initial : Model.t

  (** Replace the whole model, exactly as a snapshot listener does. *)
  val set_model : Model.t -> unit
end
