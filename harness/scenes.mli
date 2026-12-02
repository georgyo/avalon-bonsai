open! Core

(** The harness's scenes: a named {!State.Model.t} for every screen and model-driven
    dialog of the client.

    Each model is fabricated from typed records. Lobby scenes build a
    {!Avalon_core.Types.lobby_data} (its game scripted with {!Sim}) and derive the game
    with [Game.create], as the lobby snapshot listener in [State] does, so a change to the
    types or to the derivation breaks the scenes at compile time. States that live in a
    component rather than in the model (the selected login tab, an open kick dialog, a
    ticked checkbox) are reached by interacting with a scene; tests/e2e/fixture.cjs does
    that for the ones it covers. *)

type t =
  { name : string
  ; description : string
  ; model : State.Model.t
  }

(** Every scene, in display order. Names are unique. *)
val all : t list

val find : string -> t option
