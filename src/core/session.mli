open! Core
open Types

(** The pure decisions of the client's session lifecycle: what the sign-in state, the user
    document and the lobby subscription mean for what the player sees. Free of Firebase
    and the DOM so that they can be unit-tested; [State] holds the mutable side and only
    acts on what these decide. *)

(** The browser-tab title for the screen that is showing, or [None] to leave the title as
    it is. The original client set it from three components as they mounted — the login
    screen, the lobby picker (the player's name, else their email) and the lobby.

    [settled] is false while the loading or the connection-problem screen is up: neither
    says anything about where the player is, so the title stays what it was instead of
    flashing "Not Logged In" at a signed-in player whose data is still loading. [user] is
    the signed-in user, and [lobby] the lobby whose screen is showing, if one is. *)
val document_title
  :  settled:bool
  -> user:user_data option
  -> lobby:string option
  -> string option

(** A connection problem: something the screen depends on could not be loaded, or has
    stopped updating. While one stands it is shown instead of the app. *)
module Problem : sig
  (** What a problem is about — and so what has to be torn down for it to be over. From
      the widest to the narrowest. *)
  type scope =
    | App (** Firebase did not start. Nothing tears that down: only a reload helps. *)
    | Profile (** The signed-in user's document. Over once they are signed out. *)
    | Lobby (** The lobby subscription. Over once it is dropped. *)
  [@@deriving sexp_of, equal, compare]

  type t =
    { scope : scope
    ; message : string
    ; provisional : bool
    (** [true] when a watchdog gave up waiting for a listener that is still registered and
        may yet deliver, at which point the problem is over ({!heal}). [false] when the
        listener is dead: the screen behind the problem will never update again, so only
        tearing its [scope] down ({!clear}) ends it. *)
    }
  [@@deriving sexp_of, equal]

  (** The problems standing, at most one per scope. *)
  type set [@@deriving sexp_of]

  val none : set

  (** Add a problem. A dead listener stays dead: a problem that is not [provisional] is
      never replaced by a later report in its scope — least of all by a provisional one,
      which {!heal} would then take down in front of a screen that no longer updates. Any
      other problem of the scope is replaced. *)
  val report : set -> t -> set

  (** The [scope]'s listener delivered after all: drop its problem if it is provisional. *)
  val heal : set -> scope -> set

  (** The [scope] was torn down, dead listeners included: drop its problem. *)
  val clear : set -> scope -> set

  (** The problem to show: that of the widest scope, since ending a narrower one would
      still leave it standing. *)
  val showing : set -> t option
end

(** A way off a screen that may never move on by itself, besides reloading — which brings
    back the same screen when what keeps it up is stored on the server. *)
type way_out =
  | Leave_lobby of string
  | Log_out
[@@deriving sexp_of, equal, compare]

(** The ways out to offer, most fitting first, on the connection-problem screen for a
    problem of scope [problem], or else ([problem = None]) on the loading screen. [lobby]
    is the lobby the player is in or on the way into, if any, and [signed_in] whether the
    client knows who is signed in.

    - Nothing but a reload helps an [App] problem, and before sign-in there is nothing to
      get out of.
    - A player in a lobby is offered to leave it, not to log out: that would strand their
      seat, and a guest's account with it, which is why the toolbar has no Logout in a
      lobby either. Once out, the lobby picker has one.
    - A [Profile] problem means the user document cannot be relied on, so leaving may be
      refused ("You are not in that lobby") with nothing to tell the client otherwise:
      logging out is offered as well.
    - A [Profile] or [Lobby] problem is only reported while a player is signed in, even
      one whose user document has not loaded. *)
val ways_out
  :  problem:Problem.scope option
  -> signed_in:bool
  -> lobby:string option
  -> way_out list

(** What a new user document means for the lobby subscription. *)
type pointer_move =
  | Stay
  | Subscribe of string
  | Dropped of
      { lobby : string
      ; by_request : bool
      }
  (** No longer in [lobby]: drop the subscription. [by_request] when that is the leave the
      player asked for — otherwise they were kicked, or left from another session, and are
      to be told. *)
  | Moved of string
  (** Another session took the player to a different lobby: drop the subscription and
      follow. *)
[@@deriving sexp_of, equal, compare]

(** Follow the user document's lobby [pointer] — the server's word on where the player is
    — from the lobby the client is [subscribed] to. [leaving] is the lobby the player has
    asked to leave, while that request is in flight. *)
val follow_pointer
  :  pointer:string option
  -> subscribed:string option
  -> leaving:string option
  -> pointer_move
