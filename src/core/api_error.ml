open! Core

let friendly (msg : string) : string =
  (* validateValue: "<what> should be <desired> but was <actual>". *)
  let lost_race =
    String.is_substring msg ~substring:" should be "
    && String.is_substring msg ~substring:" but was "
  in
  (* With the colon this is startGame's roster mismatch ("Bad player list: A,B. In lobby:
     A,B,C"); the colon-less "Bad player list <value>" is a malformed request and stays as
     it is. *)
  let stale_roster = String.is_prefix msg ~prefix:"Bad player list: " in
  (* "User <uid> does not exist": /login has not created the user doc yet, and a reload
     runs /login again. Deliberately not "No such user", which kickPlayer also uses for a
     target who already left. *)
  let unknown_session =
    String.is_prefix msg ~prefix:"User " && String.is_suffix msg ~suffix:" does not exist"
  in
  if lost_race
  then "That action is no longer available. The game has moved on."
  else if stale_roster
  then "The player list just changed. Check the lobby and press Start Game again."
  else if unknown_session
  then "The game server doesn't know this session yet. Reload the page and try again."
  else msg
;;

let message ~(status : int) ~(status_text : string) ~(body_message : string option)
  : string
  =
  match body_message with
  | Some m when not (String.is_empty m) -> friendly m
  | Some _ | None ->
    (match status with
     | 429 -> "Too many requests. Wait a moment and try again."
     | 502 | 503 | 504 ->
       sprintf
         "The game server is temporarily unavailable (HTTP %d). Try again in a moment."
         status
     | _ ->
       (* Over HTTP/2 statusText is the empty string per the Fetch spec, which would
          render a blank toast. *)
       if String.is_empty status_text
       then sprintf "Request failed (HTTP %d)" status
       else status_text)
;;
