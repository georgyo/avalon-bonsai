open! Core
open Avalon_core

(* The code/message pairs below are what the vendored SDK bundle really rejects with
   (captured by driving it against a stubbed identitytoolkit). *)
let bare code = Auth_error.friendly ~code ~message:(sprintf "Firebase: Error (%s)." code)

let%test_unit "friendly has copy for the codes players actually hit" =
  [%test_result: string list]
    (List.map
       [ "auth/invalid-action-code"
       ; "auth/expired-action-code"
       ; "auth/argument-error"
       ; "auth/invalid-email"
       ; "auth/network-request-failed"
       ; "auth/too-many-requests"
       ; "auth/operation-not-allowed"
       ; "auth/admin-restricted-operation"
       ; "auth/user-disabled"
       ]
       ~f:bare)
    ~expect:
      [ "This sign-in link has expired or was already used."
      ; "This sign-in link has expired or was already used."
      ; "This sign-in link is incomplete or malformed."
      ; "That email address was not accepted."
      ; "Network problem. Check your connection and try again."
      ; "Too many attempts. Try again later."
      ; "This sign-in method is currently disabled."
      ; "This sign-in method is currently disabled."
      ; "This account has been disabled."
      ]
;;

let%test_unit "friendly keeps the code visible for the ones it has no copy for" =
  [%test_result: string]
    (bare "auth/internal-error")
    ~expect:"Something went wrong (auth/internal-error)."
;;

(* Server-supplied text is more specific than any fixed copy, mapped code or not. *)
let%test_unit "friendly keeps a message that says something" =
  [%test_result: string list]
    [ Auth_error.friendly
        ~code:"auth/quota-exceeded"
        ~message:
          "Firebase: Exceeded daily quota for email sign-in. (auth/quota-exceeded)."
    ; Auth_error.friendly
        ~code:"auth/unauthorized-continue-uri"
        ~message:
          "Firebase: Domain not allowlisted by project (auth/unauthorized-continue-uri)."
    ; Auth_error.friendly
        ~code:"auth/too-many-requests"
        ~message:
          "Firebase: Access to this account has been temporarily disabled due to many \
           failed login attempts. (auth/too-many-requests)."
    ]
    ~expect:
      [ "Exceeded daily quota for email sign-in. (auth/quota-exceeded)."
      ; "Domain not allowlisted by project (auth/unauthorized-continue-uri)."
      ; "Access to this account has been temporarily disabled due to many failed login \
         attempts. (auth/too-many-requests)."
      ]
;;

(* Rejections that were not a FirebaseError: [Firebase.Error.code] is "" and
   [Firebase.Error.message] is the value's own message, or "unknown error". The result
   must still read as a sentence, because the login banner appends another one. *)
let%test_unit "friendly makes a sentence of anything else" =
  [%test_result: string list]
    (List.map
       [ "unknown error"; ""; "  "; "Failed to fetch"; "boom!"; "Why?"; "Done." ]
       ~f:(fun message -> Auth_error.friendly ~code:"" ~message))
    ~expect:
      [ "Unknown error."
      ; "Unknown error."
      ; "Unknown error."
      ; "Failed to fetch."
      ; "Boom!"
      ; "Why?"
      ; "Done."
      ]
;;
