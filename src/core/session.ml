open! Core
open Types

let document_title ~settled ~(user : user_data option) ~lobby =
  if not settled
  then None
  else (
    match user, lobby with
    | None, _ -> Some "Avalon (Not Logged In)"
    | Some user, Some lobby -> Some (sprintf "Avalon - %s - %s" lobby user.name)
    | Some user, None ->
      (* A player who has never been in a lobby has no name yet, and an anonymous one no
         email either. *)
      let who =
        if String.is_empty user.name
        then Option.value user.email ~default:""
        else user.name
      in
      Some (if String.is_empty who then "Avalon" else "Avalon - " ^ who))
;;
