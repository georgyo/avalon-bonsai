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
