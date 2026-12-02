open! Core
open Types

(** What changed between two snapshots of the lobby document, as the events the UI reacts
    to (port of the comparison in [_lobbyDocUpdated] and of [GameConfig.updatePlayerList],
    client/src/avalon.ts). Pure, so the decisions about which toasts and dialogs players
    see can be unit-tested; [State] only interprets the result. *)

type event =
  | New_admin of admin
  | Users_changed
  | Game_started
  | Game_ended
  | Proposal_rejected of string (** the proposer whose team was voted down *)
  | Mission_result
  | Proposal_approved of string (** the proposer *)
  | Team_proposed of string (** the proposer *)
[@@deriving sexp_of, equal]

(** The events for going from [old] to [new_], in the order they are to be acted on: the
    admin change, then the roster change, then at most one game event. A change of game
    state ([Game_started] / [Game_ended]) takes precedence over a change of phase. *)
val detect : old:lobby_data -> new_:lobby_data -> event list

type roster_change =
  | Left of string
  | Joined of string
[@@deriving sexp_of, equal]

(** Bring the locally ordered player list [current] (the seating the admin arranges, and
    what [/startGame] is sent) in line with the lobby's [users]: leavers are dropped,
    joiners appended, and everybody else keeps their place. Also returns what changed,
    leavers first. An empty [current] adopts [users] as they are and reports no changes —
    it is the first roster seen, not a crowd joining. *)
val merge_player_list
  :  current:string list
  -> users:string list
  -> string list * roster_change list
