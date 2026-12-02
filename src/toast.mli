open! Core

(** Imperative DOM toast (replaces vue-toastification): a short message at the top of the
    page, above any open dialog, announced to screen readers. At most three show at once.

    [`Info] (the default) is an event notice ("BOB joined the lobby"): it disappears after
    2.5 s and lets clicks through to whatever is under it. [`Error] is for a failure the
    user has to read: it is marked as one, stays 5 to 10 s depending on its length, can be
    dismissed with a click, and outlives notices when the stack is full. *)

val show : ?kind:[ `Info | `Error ] -> string -> unit
