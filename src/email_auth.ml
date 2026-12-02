open! Core
open Js_of_ocaml

(** Email-link ("passwordless") sign-in. See the mli. *)

module Email = Avalon_core.Email

let noop_ok () = ()
let noop_err (_ : string) = ()

(* How long to wait for the optional mailcheck.ai screen before going ahead without it. *)
let mailcheck_timeout_ms = 5_000.

let error_message (e : Firebase.Error.t) : string =
  let code = Firebase.Error.code e in
  let message = Firebase.Error.message e in
  Console.console##warn (Js.string (sprintf "Firebase Auth error [%s]: %s" code message));
  Avalon_core.Auth_error.friendly ~code ~message
;;

let send_sign_in_link ~auth ~email ~on_ok ~on_err =
  let hostname = Ffi.window_origin () ^ "/" in
  (* Percent-encode only the email value: [encodeURI] leaves [+] alone, and the URL param
     decoder on the return trip turns [+] into a space, breaking addresses like
     alice+x@gmail.com. *)
  let encoded_email = Js.to_string (Js.encodeURIComponent (Js.string email)) in
  let url = hostname ^ "?confirmEmail=" ^ encoded_email in
  let settings = { Firebase.Auth.url; handle_code_in_app = true } in
  Firebase.Auth.send_sign_in_link_to_email auth ~email ~settings ~on_ok ~on_err:(fun e ->
    on_err (error_message e))
;;

let submit_email_addr ?(on_ok = noop_ok) ?(on_err = noop_err) ~auth email =
  let proceed () = send_sign_in_link ~auth ~email ~on_ok ~on_err in
  match Email.classify email with
  | Email.Invalid -> on_err "Not a valid email address"
  | Email.Whitelisted -> proceed ()
  | Email.Needs_check domain ->
    (* The mailcheck.ai screen is best-effort: Firebase's emailed link is the real
       verification, so an outage (or schema change) at this third-party API must not lock
       custom-domain users out of email sign-in. FAIL OPEN — any fetch or parse failure,
       and no answer within a few seconds, proceeds with sending the link — and block only
       when mailcheck positively reports the domain as invalid (no MX) or disposable. *)
    Ffi.fetch_json
      ("https://api.mailcheck.ai/domain/" ^ domain)
      ~timeout_ms:mailcheck_timeout_ms
      ~on_err:(fun (_ : Ffi.fetch_failure) -> proceed ())
      ~on_ok:(fun resp ->
        match resp.body with
        | None -> proceed ()
        | Some data ->
          let mx = Ffi.field_bool ~default:true data "mx" in
          let disposable = Ffi.field_bool ~default:false data "disposable" in
          if mx && not disposable
          then proceed ()
          else on_err "This email address appears to be invalid or disposable")
;;
