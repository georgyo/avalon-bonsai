open! Core
open Avalon_core
open Types

(** A model of how the server (server/avalon-server.ts in the original repository) writes
    the lobby document while games are played in it. A client connected throughout sees
    every write; one whose tab was suspended, or whose listen stream was reconnecting,
    sees an earlier write and then a much later one — Firestore delivers only the latest
    state — so {!Avalon_core.Transition.detect} has to be right for both. *)

type write =
  { label : string (** which server call produced the write, for failure messages *)
  ; game_no : int (** how many games have been started; [0] before the first *)
  ; events : Transition.event list
  (** what a client that saw the previous write has to be told *)
  ; data : lobby_data
  }

(** Every write to one lobby's document, in order: its creation, then two to four games
    with a fixed roster of five to ten players, each played to its end or canceled part
    way through. Deterministic in [seed]. *)
val lobby_writes : seed:int -> write list
