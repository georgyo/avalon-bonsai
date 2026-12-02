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
    admin change, then the roster change, then what happened in the game.

    [new_] need not be the write after [old]: a client that was away gets the latest state
    only. So [Game_started] and [Game_ended] are reported not just when the game state
    changed but also when the game is another one than in [old] (by
    {!Types.game_data.time_created}) — a cancel and restart seen in one step is a game
    start, a start and cancel a game end. Either is the only game event when it occurs.

    Otherwise, within one active game: [Mission_result] when [new_] has more finished
    missions than [old], wherever the game has moved on to since, followed by the event
    for the phase the game has entered, if the phase changed. *)
val detect : old:lobby_data -> new_:lobby_data -> event list

(** Whether, on [event], the local lobby state takes over the configuration of the game in
    the new snapshot — the roles it is played with and its seating — as it does on its
    first sight of the lobby. [Game_started] and [Game_ended] both do: a game end can be
    the first sight of a game whose start was never seen (a start and cancel, or a whole
    game, missed in between), and when the start was seen, taking the configuration over
    again changes nothing, since it cannot change while the game runs. *)
val adopts_game : event -> bool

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

(** Reorder the local player list [current] to follow [last], the seating of the lobby's
    last game ([game.players]): those of [last] who are still in [current] come first, in
    [last]'s order, and everybody else follows in the order they had. Always a permutation
    of [current] — a name that is in [last] twice is seated once — and [current] itself
    when [last] is empty (no game yet). *)
val seat_like : last:string list -> string list -> string list
