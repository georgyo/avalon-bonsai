open! Core
open Bonsai_web
open Avalon_core
open Types

(** Admin-selectable role list for the lobby (reads/writes the selected-roles set in
    {!State}), with an info button per role that opens its description. *)
val selectable_role_list : local_ Bonsai.graph -> Vdom.Node.t Bonsai.t

(** Read-only role list (in-game participants "Roles" tab): each row has an info button
    that opens the role's description in a dialog, as in the lobby. *)
val role_list_view : local_ Bonsai.graph -> (role list -> Vdom.Node.t) Bonsai.t
