open! Core
open Types

(** Derived game state computed from {!Types.game_data} alone (port of the [Game] class in
    client/src/avalon.ts; its [numEvil]/[numGood]/[getNumTeam] members, which no component
    of either client uses, are not ported, and with them the role map they needed). *)

type t =
  { data : game_data
  ; num_players : int
  ; current_mission_idx : int
  ; current_mission : mission option
  ; current_proposal_idx : int
  ; current_proposal : proposal option
  ; current_proposer : string option
  ; hammer : string option
  }

val create : game_data -> t
val data : t -> game_data
val state : t -> game_state
val phase : t -> phase
val players : t -> string list
val roles : t -> string list

(** The catalogue entries of {!roles} in canonical catalogue order (good roles first), as
    the Vue client's [Game.roleInfos] lists them; the server stores them evil first. Names
    the catalogue does not know are dropped. *)
val role_infos : t -> role list

val missions : t -> mission list
val outcome : t -> game_outcome option
val last_proposal : t -> proposal option
