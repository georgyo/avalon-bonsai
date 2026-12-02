open! Core
open Avalon_core
open Types

(** A miniature of the game server's state machine (server/avalon-server.ts in the Vue
    repository), used to fabricate the {!Types.game_data} a lobby document would carry at
    any point of a game.

    Scenes script a game with the functions below instead of spelling records out by hand,
    so every fixture has the shape the server really writes: the mission sizes of the
    table size, a proposal appended only when its turn comes, [votes] holding who has
    voted while a proposal is pending and who approved once it is resolved, the outcome
    messages, and so on. Each step checks that it is legal in the current phase and raises
    otherwise, so a mis-scripted scene fails loudly when the harness starts. *)

type t

(** A new game. [players] is the seating order with each player's role name;
    [first_proposer] leads the first proposal (the server picks one at random). *)
val start : ?in_game_log:bool -> first_proposer:string -> (string * string) list -> t

(** The current proposer names a team; the game moves to the proposal vote. *)
val propose : t -> string list -> t

(** While a proposal vote is open: these players have voted so far (how they voted stays
    secret until everybody has). *)
val votes_so_far : t -> string list -> t

(** Everybody has voted and these players approved. A majority sends the team on its
    mission; otherwise the next player proposes, and the fifth rejection in a row ends the
    game for evil. *)
val vote : t -> approve:string list -> t

(** While a mission is running: these team members have played their card so far. *)
val cards_so_far : t -> string list -> t

(** The mission completes with these team members playing a fail card. Three failed
    missions end the game; three successes lead to the assassination (or straight to a
    good win in a game without Merlin). *)
val mission : t -> fails:string list -> t

(** The assassin names a target; the game ends. *)
val assassinate : t -> string -> t

(** A player cancels the running game from the toolbar. *)
val cancel : t -> by:string -> t

(** The public game state, as stored in the lobby document. *)
val game : t -> game_data

(** The player's private role document: [None] for somebody who is not playing, and for
    everybody once the game has ended (the server deletes the documents). *)
val role_doc : t -> string -> role_doc option
