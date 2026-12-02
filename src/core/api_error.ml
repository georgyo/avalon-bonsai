open! Core

let message ~(status : int) ~(status_text : string) ~(body_message : string option)
  : string
  =
  match body_message with
  | Some m when not (String.is_empty m) -> m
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
