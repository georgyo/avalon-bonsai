open! Core
open Avalon_core

let message (status, status_text, body_message) =
  Api_error.message ~status ~status_text ~body_message
;;

let%test_unit "message prefers the server's text, then the status" =
  [%test_result: string list]
    (List.map
       [ 400, "", Some "Lobby not found"
       ; 429, "", Some "Name taken"
       ; 400, "Bad Request", None
       ; 500, "Internal Server Error", None
       ; 500, "", None
       ; 500, "", Some ""
       ]
       ~f:message)
    ~expect:
      [ "Lobby not found"
      ; "Name taken"
      ; "Bad Request"
      ; "Internal Server Error"
      ; "Request failed (HTTP 500)"
      ; "Request failed (HTTP 500)"
      ]
;;

(* The statuses that reach the client without a JSON body: express-rate-limit's plain-text
   429 and nginx's HTML error pages while the API container restarts. *)
let%test_unit "message explains rate limiting and an unavailable server" =
  [%test_result: string list]
    (List.map
       [ 429, "", None
       ; 429, "Too Many Requests", None
       ; 502, "", None
       ; 503, "Service Unavailable", None
       ; 504, "", None
       ]
       ~f:message)
    ~expect:
      [ "Too many requests. Wait a moment and try again."
      ; "Too many requests. Wait a moment and try again."
      ; "The game server is temporarily unavailable (HTTP 502). Try again in a moment."
      ; "The game server is temporarily unavailable (HTTP 503). Try again in a moment."
      ; "The game server is temporarily unavailable (HTTP 504). Try again in a moment."
      ]
;;
