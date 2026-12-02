open! Core

(* Worded to fit every call site: [auth/invalid-email], for one, is raised both when
   sending a link to an address Firebase rejects and when confirming a link with the wrong
   address. *)
let copy_for_code (code : string) : string option =
  match code with
  | "auth/invalid-action-code" | "auth/expired-action-code" ->
    Some "This sign-in link has expired or was already used."
  | "auth/argument-error" -> Some "This sign-in link is incomplete or malformed."
  | "auth/invalid-email" -> Some "That email address was not accepted."
  | "auth/network-request-failed" ->
    Some "Network problem. Check your connection and try again."
  | "auth/too-many-requests" -> Some "Too many attempts. Try again later."
  | "auth/operation-not-allowed" | "auth/admin-restricted-operation" ->
    Some "This sign-in method is currently disabled."
  | "auth/user-disabled" -> Some "This account has been disabled."
  | _ -> None
;;

let sentence (text : string) : string =
  let text = String.capitalize text in
  if List.exists [ "."; "!"; "?" ] ~f:(fun suffix -> String.is_suffix text ~suffix)
  then text
  else text ^ "."
;;

let friendly ~(code : string) ~(message : string) : string =
  let text = String.strip (String.chop_prefix_if_exists message ~prefix:"Firebase: ") in
  (* What the SDK says when it has nothing to add to the code. *)
  let says_nothing =
    String.is_empty text || String.equal text (sprintf "Error (%s)." code)
  in
  if not says_nothing
  then sentence text
  else (
    match copy_for_code code with
    | Some copy -> copy
    | None ->
      if String.is_empty code
      then "Unknown error."
      else sprintf "Something went wrong (%s)." code)
;;
