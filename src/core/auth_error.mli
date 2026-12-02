(** Player-facing text for a failed Firebase Auth call (sign-in, sign-out, sending or
    confirming an email link). *)

(** [friendly ~code ~message] turns a [FirebaseError]'s [code] and [message] into a
    sentence a player can act on.

    The SDK build this app ships has no prose of its own: its messages are the bare
    ["Firebase: Error (auth/invalid-action-code)."]. For those, the common codes get fixed
    copy and the rest a generic sentence that still shows the code. A message that does
    say something — the server's own text, as in
    ["Firebase: Exceeded daily quota for email sign-in. (auth/quota-exceeded)."], or a
    rejection that was not a [FirebaseError] at all — is kept, minus the ["Firebase: "]
    prefix.

    The result is never empty, starts with a capital and ends in sentence punctuation, so
    it can be followed by another sentence. *)
val friendly : code:string -> message:string -> string
