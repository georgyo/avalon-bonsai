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
