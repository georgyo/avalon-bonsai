open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
open Types
open Ui
module N = Vdom.Node

(** The login screen: email-link or anonymous sign-in. *)

module Style =
  [%css
  stylesheet
    {|
  .welcome_heading { margin: 0; font-size: 1.75rem; font-weight: 400; line-height: 1.3; }
  /* the "Online" suffix: thin + muted, matching the original's one-line lockup */
  .online { font-weight: 200; color: rgba(0,0,0,0.45); }
  .alert_error { background: #ffcdd2; color: #b71c1c; padding: 10px 14px; border-radius: 6px; margin-bottom: 12px; }
  .login_form { width: 100%; max-width: 420px; margin: 32px auto 0; }
  .tabs_gap { margin-top: 32px; width: 100%; }
  .feedback_row { align-self: flex-end; margin-top: 24px; }

  @media (min-width: 600px) {
    .welcome_heading { font-size: 2.6rem; }
  }
|}]

let user_login (local_ graph) =
  let tab, set_tab = Bonsai.state "email" graph in
  let email, set_email = Bonsai.state "" graph in
  (* An error belongs to the tab it came from: the email tab's ("Not a valid email
     address") says nothing about the anonymous Login, and may arrive after the player has
     switched tabs. *)
  let email_error, set_email_error = Bonsai.state "" graph in
  let anon_error, set_anon_error = Bonsai.state "" graph in
  let submitting, set_submitting = Bonsai.state false graph in
  let submitted, set_submitted = Bonsai.state false graph in
  let signing_in, set_signing_in = Bonsai.state false graph in
  let%arr m = State.value ()
  and tab
  and set_tab
  and email
  and set_email
  and email_error
  and set_email_error
  and anon_error
  and set_anon_error
  and submitting
  and set_submitting
  and submitted
  and set_submitted
  and signing_in
  and set_signing_in in
  (* Both submits do nothing while one is in flight. Enter in the email field, which stays
     enabled, would send another sign-in email; a second click on the anonymous Login
     would create another anonymous account. *)
  let submit_email =
    if submitting
    then Effect.Ignore
    else
      eff (fun () ->
        run (set_submitting true);
        run (set_email_error "");
        (* a new link is on its way: the old one's error is no longer the news *)
        State.clear_confirming_email_error ();
        Email_auth.submit_email_addr
          ~auth:(State.auth ())
          email
          ~on_ok:(fun () ->
            run (set_submitted true);
            run (set_submitting false))
          ~on_err:(fun e ->
            run (set_email_error e);
            run (set_submitting false)))
  in
  let anon =
    if signing_in
    then Effect.Ignore
    else
      eff (fun () ->
        run (set_anon_error "");
        run (set_signing_in true);
        State.sign_in_anonymously
          ~on_ok:(fun () -> run (set_signing_in false))
          ~on_err:(fun e ->
            run (set_anon_error e);
            run (set_signing_in false))
          ())
  in
  let alert =
    match m.confirming_email_error with
    | Some e ->
      {%html|<div *{Style.alert_error :: Ui.alert_attrs}>%{textf "%s Please try logging in again." e}</div>|}
    | None -> N.none
  in
  let strip =
    tab_strip
      ~label:"Sign-in method"
      ~active:(if String.equal tab "email" then 0 else 1)
      ~on_select:(fun i -> set_tab (if i = 0 then "email" else "anonymous"))
      [ [ N.text "Email" ]; [ N.text "Anonymous" ] ]
  in
  let email_pane =
    if not submitted
    then
      div
        ~attrs:[ Ui.pa_4; Style.login_form ]
        [ text_field
            ~typ:"email"
            ~placeholder:"Email Address"
            ~autocomplete:"email"
            ~value:email
            ~on_input:(fun s ->
              (* the error is about what was submitted: typing starts over *)
              if String.is_empty email_error
              then set_email s
              else Effect.Many [ set_email_error ""; set_email s ])
            ~extra:
              [ Vdom.Attr.create "enterkeyhint" "go"
              ; on_enter submit_email
              ; (* the next thing to do on this screen is to type *)
                Vdom.Attr.Always_focus_hook.attr
                  `Read_the_docs__this_hook_is_unpredictable
              ]
            ()
        ; error_text email_error
        ; btn
            ~attrs:[ Ui.primary ]
            ~loading:submitting
            ~on_click:submit_email
            [ N.text "Login" ]
        ]
    else
      div
        ~attrs:[ Ui.pa_4; Style.login_form ]
        [ card
            ~attrs:[ Ui.info_card ]
            [ card_text
                ~attrs:[ Ui.center ]
                [ N.p [ N.text "Check your email for the verification link" ] ]
            ]
        ; btn ~attrs:[ Ui.mt_4 ] ~on_click:(set_submitted false) [ N.text "Try Again" ]
        ]
  in
  let anon_pane =
    div
      ~attrs:[ Ui.pa_4; Style.login_form ]
      [ btn ~attrs:[ Ui.primary ] ~loading:signing_in ~on_click:anon [ N.text "Login" ]
      ; error_text anon_error
      ]
  in
  let heading =
    {%html|<h1 *{[ Style.welcome_heading ]}>Avalon: The Resistance <span *{[ Style.online ]}>Online</span></h1>|}
  in
  let subtitle =
    {%html|<p *{[ Ui.mt_4 ]}><span *{[ Ui.subtitle ]}>A game of social deduction for 5 to 10 people, now on desktop and mobile.</span></p>|}
  in
  card
    ~attrs:[ Ui.welcome ]
    [ {%html|
        <div *{[ Ui.col; Ui.center ]}>
          %{alert}
          %{card_title [ heading; subtitle ]}
          <div *{[ Style.tabs_gap ]}>%{strip}</div>
          %{if String.equal tab "email" then email_pane else anon_pane}
          <div *{[ Style.feedback_row ]}>%{feedback_link "Send feedback"}</div>
        </div>
      |}
    ]
;;
