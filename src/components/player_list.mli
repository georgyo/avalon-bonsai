open! Core
open Bonsai_web

(** In-game participants panel (live player list + Players/Roles tab toggle). [selected]
    and [update_selected] are the shared team-selection state owned by {!Game_board}; the
    updater is functional, so toggles queued within one frame compose. *)
val game_participants
  :  selected:string list Bonsai.t
  -> update_selected:((string list -> string list) -> unit Effect.t) Bonsai.t
  -> local_ Bonsai.graph
  -> Vdom.Node.t Bonsai.t
