(** Player-facing text for a REST call the game server answered with a non-2xx status. *)

(** The text to show for a failed response. In order of preference: the non-empty
    [message] of the server's JSON error body; a fixed sentence for the statuses that
    normally arrive without one (the rate limiter's 429 and the proxy's 502/503/504 while
    the server restarts); the HTTP reason phrase; ["Request failed (HTTP <status>)"].
    Never the empty string. *)
val message : status:int -> status_text:string -> body_message:string option -> string
