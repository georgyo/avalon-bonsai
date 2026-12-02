(** Player-facing text for a REST call the game server answered with a non-2xx status. *)

(** Rewrites the server's developer-facing validation messages into player-facing copy;
    every other message is returned unchanged. The server words these for its own logs:
    ["game.phase should be PROPOSAL_VOTE but was MISSION_VOTE"] for an action that lost a
    race with the game moving on, both sorted rosters for a start request whose player
    list is out of date, a raw uid for a session it has no user doc for. *)
val friendly : string -> string

(** The text to show for a failed response. In order of preference: the non-empty
    [message] of the server's JSON error body, through {!friendly}; a fixed sentence for
    the statuses that normally arrive without one (the rate limiter's 429 and the proxy's
    502/503/504 while the server restarts); the HTTP reason phrase;
    ["Request failed (HTTP <status>)"]. Never the empty string. *)
val message : status:int -> status_text:string -> body_message:string option -> string
