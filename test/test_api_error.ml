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

let%test_unit "friendly rewrites the server's validation internals" =
  let moved_on = "That action is no longer available. The game has moved on." in
  [%test_result: string list]
    (List.map
       [ "game.state should be ACTIVE but was ENDED"
       ; "game.phase should be PROPOSAL_VOTE but was MISSION_VOTE"
       ; "Mission state should be PENDING but was SUCCESS"
       ; "Proposal state should be PENDING but was APPROVED"
       ; "Bad player list: ALICE,BOB,CARL,DAVE,EVE. In lobby: \
          ALICE,BOB,CARL,DAVE,EVE,FRANK"
       ; "User hW3xkQ0aZ1 does not exist"
       ]
       ~f:Api_error.friendly)
    ~expect:
      [ moved_on
      ; moved_on
      ; moved_on
      ; moved_on
      ; "The player list just changed. Check the lobby and press Start Game again."
      ; "The game server doesn't know this session yet. Reload the page and try again."
      ]
;;

let%test_unit "friendly leaves messages that already read fine alone" =
  let unchanged =
    [ "Name taken"
    ; "Lobby XYZ does not exist"
    ; "No such user"
    ; "Cannot join while game is in progress"
    ; "Game already in progress"
    ; "Bad player list ALICE"
    ; "You have already voted"
    ; "Request failed (HTTP 502)"
    ; ""
    ]
  in
  [%test_result: string list] (List.map unchanged ~f:Api_error.friendly) ~expect:unchanged
;;

let%test_unit "message applies friendly to the server's text" =
  [%test_result: string]
    (message (400, "", Some "game.state should be ACTIVE but was ENDED"))
    ~expect:"That action is no longer available. The game has moved on."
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
