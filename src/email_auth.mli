open! Core

(** Email-link ("passwordless") sign-in: validate the address shape, screen obviously
    invalid/disposable domains via mailcheck.ai, then have Firebase email a sign-in link.
    This flow talks only to Firebase auth and the network — it has no dependency on the
    application model. *)

(** The text to show a player for a failed Firebase Auth call — any of them, not only the
    email-link ones: the SDK's own message is a bare ["Firebase: Error (auth/<code>)."],
    so it is mapped through {!Avalon_core.Auth_error.friendly}. The raw code and message
    are logged to the console. *)
val error_message : Firebase.Error.t -> string

val submit_email_addr
  :  ?on_ok:(unit -> unit)
  -> ?on_err:(string -> unit)
  -> auth:Firebase.Auth.t
  -> string
  -> unit
