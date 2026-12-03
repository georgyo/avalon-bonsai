open! Core
open Types

(** The canonical role catalog and team sizing (port of common/avalonlib.ts). *)

val roles : role list
val role_map : role String.Map.t
val selectable_roles : role list

(** The roles among [selected] that an admin can choose, in catalog order: what
    [/startGame] is to be sent. [selected] also holds the fillers the server dealt in the
    last game, which nobody can untick; the server pads the teams with fillers by itself,
    and takes the special roles it is sent in catalog order up to the team size — where a
    leftover EVIL MINION, coming before ASSASSIN, takes the seat of a ticked ASSASSIN. *)
val selected_role_names : String.Set.t -> string list

(** Index of a role name in the canonical [roles] order, or [-1] if unknown. *)
val role_index : string -> int

(** Number of evil players for a given table size; [None] outside 5..10. *)
val get_num_evil_for_game_size : int -> int option

(** {2 Names and lobby codes}

    These mirror what the game server accepts (validateName and validateLobbyId in
    server/avalon-server.ts), so that the client can say what is wrong before it asks, and
    must be kept in step with it: a client stricter than the server would refuse names the
    server takes. *)

(** The most characters a player name may have. *)
val max_name_length : int

(** Why the server would refuse [name] as a player name, worded as the original client did
    ("Name must contain only letters (A-Z)"), or [None] if it would take it: one to
    [max_name_length] capital letters A-Z, and no role name ("MERLIN"). *)
val name_error : string -> string option

(** [code] is a lobby code as the server accepts one: exactly three capital letters A-Z. *)
val is_lobby_code : string -> bool

(** Why [code] cannot become a lobby code by typing on, or [None]: a partly typed code
    ("XK") is no error, only not yet a code (see [is_lobby_code]). *)
val lobby_code_error : string -> string option

(** The special roles of [selected] (the roles a [/startGame] sends) that the server will
    leave out of a [num_players] game, in catalog order: per team it deals the first of
    the selected roles in catalog order, as many as the team has seats, and fillers to the
    rest. ASSASSIN, last in the catalog, is the first to go. [[]] outside 5..10 players. *)
val dropped_roles : num_players:int -> selected:string list -> string list
