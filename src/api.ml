open! Core
open Js_of_ocaml

(** REST client, port of client/src/avalon-api-rest.ts. Each call fetches a fresh Firebase
    ID token, then POSTs JSON to <api_base>/<endpoint> with the X-Avalon-Auth header. *)

(* The requests go straight to the production REST server rather than a same-origin /api
   path, so the client needs no reverse proxy in front of it and can be served from
   anywhere as static files. api.avalon.onl (unlike avalon.onl) answers CORS preflights
   and reflects allowed origins (ocaml.avalon.onl, avalon.onl, localhost — the map in
   georgyo/nix-conf hosts/hydra/containers/avalon/default.nix), so the calls work
   cross-origin from those. *)
let api_base = "https://api.avalon.onl/api"

(* How long a call may take before it is reported as failed. Generous, because a false
   alarm costs a spurious error on a slow mobile connection; finite, because without it a
   stalled connection leaves the caller's spinner or optimistic state up indefinitely. *)
let request_timeout_ms = 30_000.

(* The text for a non-2xx response. *)
let error_message ~endpoint (resp : Ffi.response) : string =
  (* The [message] of the server's JSON error body, when it sent one. An error body of
     some other shape — a [message] that is not a string — counts as not having one. *)
  let body_message =
    Option.bind resp.body ~f:(fun json ->
      try Ffi.field_string_opt json "message" with
      | _ -> None)
  in
  let msg =
    Avalon_core.Api_error.message
      ~status:resp.status
      ~status_text:resp.status_text
      ~body_message
  in
  (* When the player is shown something other than the server's own words (see
     [Api_error.friendly]), keep those in the console for diagnosis. *)
  (match body_message with
   | Some raw when not (String.equal raw msg) ->
     Console.console##warn (Js.string (sprintf "%s: %s" endpoint raw))
   | Some _ | None -> ());
  msg
;;

let post
  ~(auth : Firebase.Auth.t)
  ~(endpoint : string)
  ~(data : (string * Ffi.any) list)
  ~(on_ok : Ffi.any -> unit)
  ~(on_err : string -> unit)
  : unit
  =
  match Firebase.Auth.current_user auth with
  | None -> on_err "Not signed in"
  | Some user ->
    Firebase.Auth.User.get_id_token
      user
      ~force_refresh:false
      ~on_err:(fun _ -> on_err "Could not get auth token")
      ~on_ok:(fun id_token ->
        let headers =
          Ffi.obj
            [ "Content-Type", Ffi.of_string "application/json"
            ; "X-Avalon-Auth", Ffi.of_string id_token
            ]
        in
        let body = Js._JSON##stringify (Ffi.obj data) in
        Ffi.fetch_json
          (api_base ^ "/" ^ endpoint)
          ~opts:
            [ "method", Ffi.of_string "POST"
            ; "headers", headers
            ; "body", Ffi.inject body
            ]
          ~timeout_ms:request_timeout_ms
          ~on_err:(fun failure ->
            on_err
              (match failure with
               | Ffi.Timed_out ->
                 "The game server didn't respond. Check your connection and try again."
               | Ffi.Unreachable -> "Network error"))
          ~on_ok:(fun resp ->
            if resp.ok
            then
              (* No JSON body is normal for a 2xx: most endpoints answer with a bare
                 [res.end()]. *)
              on_ok (Option.value resp.body ~default:(Ffi.obj []))
            else on_err (error_message ~endpoint resp)))
;;

let ignore_ok _ = ()
let ignore_err _ = ()

let login ?(on_ok = ignore_ok) ?(on_err = ignore_err) ~auth (email : string option) =
  let email_value =
    match email with
    | Some e -> Ffi.of_string e
    | None -> Ffi.null_value
  in
  post ~auth ~endpoint:"login" ~data:[ "email", email_value ] ~on_ok ~on_err
;;

let join_lobby ~on_ok ~on_err ~auth ~name ~lobby =
  post
    ~auth
    ~endpoint:"joinLobby"
    ~data:[ "name", Ffi.of_string name; "lobby", Ffi.of_string lobby ]
    ~on_ok
    ~on_err
;;

let create_lobby ~on_ok ~on_err ~auth ~name =
  post ~auth ~endpoint:"createLobby" ~data:[ "name", Ffi.of_string name ] ~on_ok ~on_err
;;

let leave_lobby ?(on_ok = ignore_ok) ?(on_err = ignore_err) ~auth ~lobby () =
  post ~auth ~endpoint:"leaveLobby" ~data:[ "lobby", Ffi.of_string lobby ] ~on_ok ~on_err
;;

let kick_player ?(on_ok = ignore_ok) ?(on_err = ignore_err) ~auth ~lobby ~name () =
  post
    ~auth
    ~endpoint:"kickPlayer"
    ~data:[ "lobby", Ffi.of_string lobby; "name", Ffi.of_string name ]
    ~on_ok
    ~on_err
;;

let cancel_game ?(on_ok = ignore_ok) ?(on_err = ignore_err) ~auth ~lobby ~name () =
  post
    ~auth
    ~endpoint:"cancelGame"
    ~data:[ "lobby", Ffi.of_string lobby; "name", Ffi.of_string name ]
    ~on_ok
    ~on_err
;;

let vote_team
  ?(on_ok = ignore_ok)
  ?(on_err = ignore_err)
  ~auth
  ~lobby
  ~name
  ~mission
  ~proposal
  ~vote
  ()
  =
  post
    ~auth
    ~endpoint:"voteTeam"
    ~data:
      [ "lobby", Ffi.of_string lobby
      ; "name", Ffi.of_string name
      ; "mission", Ffi.of_int mission
      ; "proposal", Ffi.of_int proposal
      ; "vote", Ffi.of_bool vote
      ]
    ~on_ok
    ~on_err
;;

let start_game
  ?(on_ok = ignore_ok)
  ?(on_err = ignore_err)
  ~auth
  ~lobby
  ~player_list
  ~roles
  ~in_game_log
  ()
  =
  post
    ~auth
    ~endpoint:"startGame"
    ~data:
      [ "lobby", Ffi.of_string lobby
      ; "playerList", Ffi.of_str_list player_list
      ; "roles", Ffi.of_str_list roles
      ; "options", Ffi.obj [ "inGameLog", Ffi.of_bool in_game_log ]
      ]
    ~on_ok
    ~on_err
;;

let propose_team
  ?(on_ok = ignore_ok)
  ?(on_err = ignore_err)
  ~auth
  ~lobby
  ~name
  ~mission
  ~proposal
  ~team
  ()
  =
  post
    ~auth
    ~endpoint:"proposeTeam"
    ~data:
      [ "lobby", Ffi.of_string lobby
      ; "name", Ffi.of_string name
      ; "mission", Ffi.of_int mission
      ; "proposal", Ffi.of_int proposal
      ; "team", Ffi.of_str_list team
      ]
    ~on_ok
    ~on_err
;;

let do_mission
  ?(on_ok = ignore_ok)
  ?(on_err = ignore_err)
  ~auth
  ~lobby
  ~name
  ~mission
  ~proposal
  ~vote
  ()
  =
  post
    ~auth
    ~endpoint:"doMission"
    ~data:
      [ "lobby", Ffi.of_string lobby
      ; "name", Ffi.of_string name
      ; "mission", Ffi.of_int mission
      ; "proposal", Ffi.of_int proposal
      ; "vote", Ffi.of_bool vote
      ]
    ~on_ok
    ~on_err
;;

let assassinate ?(on_ok = ignore_ok) ?(on_err = ignore_err) ~auth ~lobby ~name ~target () =
  post
    ~auth
    ~endpoint:"assassinate"
    ~data:
      [ "lobby", Ffi.of_string lobby
      ; "name", Ffi.of_string name
      ; "target", Ffi.of_string target
      ]
    ~on_ok
    ~on_err
;;
