(** The local screening of an address typed into the email sign-in form, before anything
    is sent anywhere. *)

type t =
  | Invalid (** Not shaped like an address at all. *)
  | Whitelisted
  (** At one of the big providers: no need to ask anyone about the domain. *)
  | Needs_check of string
  (** Well-formed; the payload is the domain to screen for being fake or disposable. *)
[@@deriving compare, sexp_of]

(** Accepts exactly what the original client's best-effort [/^[^\s@]+@[^\s@]+\.[^\s@]+$/]
    accepts: no whitespace anywhere, a single [@] with something before it, and after it a
    domain with a dot that has something on both sides. The input is UTF-8 and is judged
    by character, as the JS regexp judges it, not by byte: ["à"] is not a space although
    its encoding ends in the byte 0xA0, and the ideographic space U+3000 is one. The
    whitelist comparison is case-sensitive, as in the original. *)
val classify : string -> t
