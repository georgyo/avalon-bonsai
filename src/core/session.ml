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

module Problem = struct
  type scope =
    | App
    | Profile
    | Lobby
  [@@deriving sexp_of, equal, compare]

  type t =
    { scope : scope
    ; message : string
    ; provisional : bool
    }
  [@@deriving sexp_of, equal]

  type set = t list [@@deriving sexp_of]

  let none = []
  let clear set scope = List.filter set ~f:(fun p -> not (equal_scope p.scope scope))

  let heal set scope =
    List.filter set ~f:(fun p -> not (equal_scope p.scope scope && p.provisional))
  ;;

  let report set problem =
    match List.find set ~f:(fun p -> equal_scope p.scope problem.scope) with
    | Some { provisional = false; _ } -> set
    | Some { provisional = true; _ } | None -> problem :: clear set problem.scope
  ;;

  let showing set = List.min_elt set ~compare:(fun a b -> compare_scope a.scope b.scope)
end

type way_out =
  | Leave_lobby of string
  | Log_out
[@@deriving sexp_of, equal, compare]

let ways_out ~(problem : Problem.scope option) ~signed_in ~lobby =
  match problem, lobby with
  | Some App, _ -> []
  | None, _ when not signed_in -> []
  | Some Profile, Some lobby -> [ Leave_lobby lobby; Log_out ]
  | (Some Lobby | None), Some lobby -> [ Leave_lobby lobby ]
  | (Some (Profile | Lobby) | None), None -> [ Log_out ]
;;

type pointer_move =
  | Stay
  | Subscribe of string
  | Dropped of
      { lobby : string
      ; by_request : bool
      }
  | Moved of string
[@@deriving sexp_of, equal, compare]

let follow_pointer ~pointer ~subscribed ~leaving =
  match pointer, subscribed with
  | None, None -> Stay
  | Some lobby, None -> Subscribe lobby
  | None, Some lobby ->
    Dropped { lobby; by_request = [%equal: string option] leaving (Some lobby) }
  | Some lobby, Some subscribed ->
    if String.equal lobby subscribed then Stay else Moved lobby
;;
