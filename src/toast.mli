open! Core

(** Imperative DOM toast (replaces vue-toastification): a short message at the top of the
    page for 2.5 s, above any open dialog, announced to screen readers. *)

val show : string -> unit
