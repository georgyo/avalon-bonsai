open! Core
open Bonsai_web
open Bonsai.Let_syntax
open Avalon_core
open Types
module N = Vdom.Node
module A = Vdom.Attr

(** Shared UI foundation: the generic "design system" used by every component — the small
    set of node-building helpers ([div]/[card]/[btn]/[fa]/[modal]/[text_field]/...) plus
    the reusable layout, spacing, typography, button, card, tab and list-item style
    classes.

    Component-specific styling is co-located in each component module instead (e.g. the
    welcome heading in {!Login}, the mission tab colours in {!Missions}); only the
    generic, cross-component vocabulary lives here.

    A handful of class names are kept as literal (un-hashed) strings because the
    Playwright e2e suite and imperative DOM code select on them ([v-list], [v-list-item],
    [lobby-name], [bottom-sheet], the FontAwesome [fa-layers] helper, and the icon-font
    classes from [fa]); those live as plain CSS in [web/index.html]. *)

module Style =
  [%css
  stylesheet
    {|
  @keyframes spin { to { transform: rotate(360deg); } }

  .app { min-height: 100vh; background: #303f9f; }

  /* layout helpers */
  .container { max-width: 1100px; margin: 0 auto; padding: 16px; }
  .row { display: flex; flex-direction: row; gap: 8px; }
  .col { display: flex; flex-direction: column; }
  /* (min-width: 0 lets a column shrink below its content, so that the ellipsis of a long
     name in a list row engages instead of the column overflowing the page) */
  .col6 { display: flex; flex-direction: column; flex: 1 1 320px; min-width: 0; }
  .wrap { flex-wrap: wrap; }
  .center { align-items: center; justify-content: center; text-align: center; }
  .center_v { align-items: center; }
  .start { align-items: flex-start; }
  .fill { min-height: 70vh; }
  .spacer { flex: 1 1 auto; }
  .ga_2 { gap: 8px; }
  .pt_2 { padding-top: 8px; }
  .pt_6 { padding-top: 24px; }
  .pt_8 { padding-top: 32px; }
  .mt_4 { margin-top: 16px; }
  .mt_6 { margin-top: 24px; }
  .pa_4 { padding: 16px; }

  /* typography */
  .fw { font-weight: 600; }
  .text_h4 { font-size: 1.8rem; font-weight: 500; }
  .text_h5 { font-size: 1.5rem; font-weight: 500; }
  .text_h6 { font-size: 1.15rem; font-weight: 500; }
  .caption { font-size: 0.8rem; }
  /* section header (overline) for labels sitting on the dark indigo page */
  .label { color: rgba(224,247,250,0.95); font-size: 0.8125rem; font-weight: 500; letter-spacing: 0.08em; text-transform: uppercase; }
  .subtitle { font-size: 1rem; }
  .upper { text-transform: uppercase; }

  /* cards */
  .card { background: #eceff1; border-radius: 8px; box-shadow: 0 2px 6px rgba(0,0,0,0.3); overflow: hidden; margin: 4px 0; }
  .card_title { padding: 12px 16px; font-size: 1.15rem; font-weight: 500; }
  .card_title h3 { margin: 0; font-size: 1.25rem; font-weight: 500; }
  .card_text { padding: 12px 16px; }
  .title_bar { background: #b3e5fc; display: flex; align-items: center; gap: 8px; }

  /* buttons */
  .btn {
    display: inline-flex; align-items: center; justify-content: center; gap: 6px;
    background: #e0e0e0; color: rgba(0,0,0,0.87); border: none; border-radius: 4px;
    padding: 8px 16px; min-width: 88px; font-size: 0.875rem; font-weight: 500; letter-spacing: 0.03em;
    font-family: inherit; cursor: pointer; text-transform: none; text-decoration: none;
    transition: background-color 0.15s, box-shadow 0.15s;
    box-shadow: 0 3px 1px -2px rgba(0,0,0,0.2), 0 2px 2px 0 rgba(0,0,0,0.14), 0 1px 5px 0 rgba(0,0,0,0.12);
  }
  /* hover fills only on devices with real hover: on touch, the :hover state sticks
     after a tap and leaves buttons looking permanently pressed */
  @media (hover: hover) {
    .btn:hover:not(:disabled, [aria-disabled="true"]) { background: #d0d0d0; }
    .primary:hover:not(:disabled, [aria-disabled="true"]) { background: #303f9f; }
    .success:hover:not(:disabled, [aria-disabled="true"]) { background: #1b5e20; }
    .danger:hover:not(:disabled, [aria-disabled="true"]) { background: #b71c1c; }
    .cta_on_dark:hover:not(:disabled, [aria-disabled="true"]) { background: #e8eaf6; }
    .outlined:hover:not(:disabled, [aria-disabled="true"]) { background: rgba(255,255,255,0.12); }
  }
  /* the keyboard focus ring, two-tone so that it reads on every surface: the navy inner
     band on the light cards, tabs and title bars (9.8:1 or better), the white outer band
     on the indigo page and toolbar (7.7:1 or better) */
  .btn:focus-visible { outline: 2px solid #fff; outline-offset: 2px; box-shadow: 0 0 0 2px #1a237e; }
  .btn:active:not(:disabled):not(:focus-visible) { box-shadow: none; }
  /* a busy button (see [btn ~busy]) looks disabled, but stays focusable */
  .btn:disabled, .btn[aria-disabled="true"] { background: #e0e0e0; color: rgba(0,0,0,0.38); box-shadow: none; cursor: default; }
  .primary { background: #3949ab; color: #fff; }
  .primary:disabled { background: #9fa8da; color: rgba(255,255,255,0.8); }
  .success { background: #2e7d32; color: #fff; }
  .danger { background: #c62828; color: #fff; }
  /* the filled CTA for buttons sitting directly on the indigo page, where .primary's
     indigo would disappear into the background */
  .cta_on_dark { background: #fff; color: #303f9f; }
  .icon_btn { background: transparent; box-shadow: none; padding: 4px 6px; min-width: 0; }
  .icon_btn:disabled, .icon_btn[aria-disabled="true"] { background: transparent; }
  .outlined { background: transparent; border: 1px solid rgba(255,255,255,0.6); color: #fff; }
  .actions { justify-content: flex-end; gap: 8px; padding: 8px 16px; }

  /* tabs (Vuetify v-tabs look: text with an active underline indicator) */
  .tabs { display: flex; gap: 0; justify-content: center; border-bottom: 1px solid rgba(0,0,0,0.12); }
  .tab {
    flex: 1; background: transparent; box-shadow: none; border-radius: 0; min-width: 0;
    color: rgba(0,0,0,0.6); padding: 12px 16px; border-bottom: 2px solid transparent;
  }
  .tab_active { background: transparent; color: #3949ab; border-bottom-color: #3949ab; font-weight: 500; }
  /* variant for a tab strip sitting directly on the dark indigo page */
  .tab_dark { color: rgba(255,255,255,0.7); }
  .tab_dark.tab_active { color: #90caf9; border-bottom-color: #90caf9; }
  /* like the button fills above (and after them, to win over .btn:hover): real-hover
     devices only, since :hover sticks after a tap on touch */
  @media (hover: hover) {
    .tab:hover:not(:disabled) { background: rgba(0,0,0,0.04); }
    .tab_dark:hover:not(:disabled) { background: rgba(255,255,255,0.08); }
  }
  /* tabs draw the same two bands inside their edge: a neighbouring tab's fill would paint
     over a ring outside it */
  .tab:focus-visible { outline-offset: -2px; box-shadow: inset 0 0 0 4px #1a237e; }

  /* list-item internals; the .v-list / .v-list-item rules themselves are global (index.html) */
  /* the icons before the name keep their room (an explicit min-width replaces flex's
     [min-width: auto], so it takes [flex-shrink: 0] to stop them shrinking): a long name
     gives up its own, and is ellipsized, rather than run over the seat arrows */
  .li_prepend { display: flex; align-items: center; gap: 6px; min-width: 28px; flex-shrink: 0; }
  .li_mid { width: 36px; display: flex; align-items: center; justify-content: center; }
  .li_title { flex: 1 1 auto; min-width: 0; max-width: 100%; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .li_append { min-width: 28px; text-align: right; }
  /* wraps a row's checkbox + name in a <label> without disturbing the flex row layout */
  .li_label { display: contents; }

  /* text fields (Vuetify filled variant: grey fill, bottom rule, rounded top) */
  .text_field {
    width: 100%; padding: 12px 12px; border: none; border-bottom: 1px solid rgba(0,0,0,0.42);
    border-radius: 4px 4px 0 0; font-size: 1rem; font-family: inherit; color: rgba(0,0,0,0.87);
    background: rgba(0,0,0,0.06); margin-bottom: 8px;
  }
  /* focus keeps the 1px border and fakes the 2px rule with a shadow, so the layout never shifts */
  .text_field:focus { outline: none; border-bottom: 1px solid #3949ab; box-shadow: 0 1px 0 0 #3949ab; background: rgba(0,0,0,0.09); }
  /* (the UA placeholder grey is about 3.5:1 on the fill; opacity: 1 undoes Firefox's own) */
  .text_field::placeholder { color: rgba(0,0,0,0.6); opacity: 1; }
  /* A labelled field (Vuetify's filled field): the label rests inside the empty field like
     a placeholder and floats up, small, once the field has focus or text, so what the
     field is for stays on screen after typing. The input keeps its placeholder attribute
     (selectors rely on it, and :placeholder-shown is how CSS knows it is empty), but the
     label is what shows. */
  .field { position: relative; display: block; width: 100%; margin-bottom: 8px; text-align: left; }
  .field .text_field { margin-bottom: 0; padding: 22px 12px 6px; }
  .field .text_field::placeholder { color: transparent; }
  .field_label {
    position: absolute; left: 12px; top: 6px; max-width: calc(100% - 24px);
    overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
    font-size: 0.75rem; line-height: 1.2; color: rgba(0,0,0,0.6); pointer-events: none;
    transition: top 0.15s, font-size 0.15s, color 0.15s;
  }
  .text_field:placeholder-shown:not(:focus) + .field_label { top: 15px; font-size: 1rem; }
  .text_field:focus + .field_label { color: #3949ab; }
  .field_error { background: #ffebee; color: #c62828; padding: 4px 10px; border-radius: 4px; font-size: 0.85rem; margin-bottom: 8px; }

  /* welcome / hero card (login + the connection-error screen); wide enough that the
     "Avalon: The Resistance Online" lockup fits on one line on desktop */
  .welcome { padding: 40px 32px; text-align: center; background: #e0f7fa; max-width: 760px; margin: 24px auto; }

  /* dialog content card (rendered inside a toplayer modal — see [modal] below) */
  .overlay_card { background: #e0f7fa; border-radius: 8px; max-width: 460px; width: 100%; max-height: 90vh; overflow: auto; }
  /* toplayer modal container: center it in the top layer and dim the background */
  .modal_box { position: fixed; inset: 0; margin: auto; width: fit-content; height: fit-content; max-width: calc(100vw - 32px); max-height: calc(100vh - 32px); border: none; background: transparent; padding: 0; overflow: visible; }
  .modal_box::backdrop { background: rgba(0,0,0,0.5); }
  /* A real element behind the dialog that takes the "tap outside": WebKit on touch
     devices only turns a tap into a click when the tapped node (or an ancestor below
     <body>) has a click listener of its own, so a tap on the inert page never reaches
     toplayer's window-level click-outside listener (iOS could not close a dialog that
     way). [modal_layer] is display: contents, so the content stays a direct flex item of
     the toplayer container (the bottom sheet relies on that for its full width). */
  .modal_layer { display: contents; }
  .modal_scrim { position: fixed; inset: 0; z-index: -1; -webkit-tap-highlight-color: transparent; }

  /* FontAwesome layering; .fa-layers itself is global (index.html) — a centering grid,
     so the numeral needs no manual offset */
  .layers_text { font-size: 0.55em; font-weight: 700; color: #212121; }
  /* a marker drawn around the other layers (Font Awesome's transform="grow-13", which the
     Vue client used: 1 + 13/16); a transform leaves the layout alone. A transformed layer
     paints above unpositioned siblings, so the layers drawn over it are positioned. */
  .layer_grow { transform: scale(1.8125); }
  .layer_front { position: relative; }

  /* spinners (border-top picks up currentColor, so it reads on dark and light buttons alike) */
  .spinner { display: inline-block; border: 3px solid rgba(0,0,0,0.2); border-top-color: currentColor; border-radius: 50%; width: 18px; height: 18px; animation: spin 0.8s linear infinite; }
  .spinner_lg { display: inline-block; border: 8px solid rgba(0,0,0,0.2); border-top-color: yellow; border-radius: 50%; width: 120px; height: 120px; animation: spin 0.8s linear infinite; }
  /* the OS "reduce motion" setting (after the rules it overrides: a media query adds no
     specificity). The small spinner always sits beside a label that says what is pending
     ("Waiting for ALICE ...", a busy button's text), often for minutes, so it stops; the
     loader is alone on screen, so it keeps turning, slowly. */
  @media (prefers-reduced-motion: reduce) {
    .spinner { animation: none; }
    .spinner_lg { animation-duration: 2.4s; }
    .field_label { transition: none; }
  }

  @media (max-width: 599px) {
    .container { padding: 8px; }
    .welcome { padding: 20px 12px; }
    .li_prepend { min-width: 20px; }
    .li_mid { width: 28px; }   /* the crown's box (Player_list) */
    .icon_btn { min-width: 40px; min-height: 40px; }
  }
  /* touch screens of any width (tablets, phones in landscape) keep the 40px tap target
     too: at 26x24 the seat arrows and the kick button are easy to mistake for each other */
  @media (pointer: coarse) {
    .icon_btn { min-width: 40px; min-height: 40px; }
  }
|}]

(* ---- effect / formatting helpers ---- *)
let run (e : unit Effect.t) : unit = Effect.Expert.handle_non_dom_event_exn e
let eff f = Effect.of_thunk f
let textf fmt = Printf.ksprintf N.text fmt

(* On keydown, not keyup: an Enter whose keydown activated a button that then mounts and
   focuses a field (the Email tab, Try Again, Join Lobby) lets its keyup land on that
   field, which must not count as a submission. Auto-repeat keydowns (Enter held through
   the focus move) and the Enter that commits an IME composition (isComposing, or Safari's
   keyCode 229) are ignored too. *)
let on_enter e =
  A.on_keydown (fun ev ->
    if Float.equal (Js_of_ocaml.Js.float_of_number ev##.keyCode) 13.
       && (not (Js_of_ocaml.Js.to_bool ev##.isComposing))
       && not (Js_of_ocaml.Js.to_bool ev##.repeat)
    then e
    else Effect.return ())
;;

(* ---- building blocks, rendered with ppx_html + the Style module ---- *)
let div ?(attrs = []) children = {%html|<div *{attrs}>*{children}</div>|}
let spanc ?(attrs = []) children = {%html|<span *{attrs}>*{children}</span>|}
let card ?(attrs = []) children = {%html|<div *{Style.card :: attrs}>*{children}</div>|}

let card_title ?(attrs = []) children =
  {%html|<div *{Style.card_title :: attrs}>*{children}</div>|}
;;

let card_text ?(attrs = []) children =
  {%html|<div *{Style.card_text :: attrs}>*{children}</div>|}
;;

let btn
  ?(attrs = [])
  ?(disabled = false)
  ?(loading = false)
  ?(busy = false)
  ~on_click
  children
  =
  let attrs =
    (Style.btn :: attrs)
    @ (if disabled || loading then [ A.disabled' true ] else [])
    @
    if busy then [ A.create "aria-disabled" "true"; A.create "aria-busy" "true" ] else []
  in
  let on_click = if busy then Effect.Ignore else on_click in
  (* keep the label while loading (prepend the spinner) so the button doesn't collapse *)
  let children =
    if loading || busy
    then {%html|<span *{[ Style.spinner ]}></span>|} :: children
    else children
  in
  {%html|<button *{attrs} on_click=%{fun _ -> on_click}>*{children}</button>|}
;;

(* The content card of every dialog: a title bar, the text, and the row of buttons. *)
let dialog ?(title_attrs = [ Style.title_bar ]) ~title ~actions body =
  div
    ~attrs:[ Style.overlay_card ]
    [ card_title ~attrs:title_attrs title
    ; card_text body
    ; div ~attrs:[ Style.row; Style.actions ] actions
    ]
;;

(* An icon-font glyph. It is decorative (hidden from assistive tech, so the font's
   private-use character does not end up in the name of the button or row around it)
   unless it carries meaning of its own: then [label] says what it shows. *)
let fa ?(color = "") ?(fixed_width = false) ?label ?(attrs = []) kind name =
  let classes = if fixed_width then [ kind; name; "fa-fw" ] else [ kind; name ] in
  let style =
    if String.is_empty color then [] else [ A.style (Css_gen.color (`Name color)) ]
  in
  let a11y =
    match label with
    | None -> [ A.create "aria-hidden" "true" ]
    | Some label -> [ A.create "role" "img"; A.create "aria-label" label ]
  in
  N.create "i" ~attrs:((A.classes classes :: style) @ a11y @ attrs) []
;;

(* a button showing only an icon: [label] is its accessible name (the icon is hidden) *)
let icon_button ?(attrs = []) ?disabled ?(busy = false) ~label ~on_click icon =
  btn
    ~attrs:(Style.icon_btn :: A.create "aria-label" label :: attrs)
    ?disabled
    ~busy
    ~on_click
    (* busy, the spinner takes the icon's place *)
    (if busy then [] else [ icon ])
;;

(* the only good/evil cue in the role lists and the role dialogs' titles *)
let team_icon (t : team) =
  match t with
  | Good -> fa ~label:"Good team" "fab" "fa-old-republic"
  | Evil -> fa ~label:"Evil team" ~color:"red" "fab" "fa-empire"
;;

(* FontAwesome icon stacking; [fa-layers] is kept as a literal class (it is the external
   library's hook, styled globally in index.html). *)
let fa_layers ?(attrs = []) children =
  {%html|<span *{A.class_ "fa-layers" :: attrs}>*{children}</span>|}
;;

(* A centered, dimmed, focus-trapped, Esc/click-outside-closable modal (toplayer), shown
   while [value] is [Some]. The modal is portaled into the browser's top layer, so this is
   a graph-level component returning [unit] rather than a node to splice into the tree.
   Closing (Esc, click-outside, or a [~close]-driven button) runs [on_close]; typically
   that clears the same [value] option you pass in.

   The click outside is taken by [modal_scrim], an element of the dialog's own that covers
   the viewport behind the content (see the stylesheet for why). Toplayer's [Autoclose]
   still handles Esc; it counts a click on the scrim as inside the dialog, so the two
   never both close it. What it still sees as outside are clicks on other top-layer
   elements, such as a toast shown above the dialog: those leave it open. A [persistent]
   dialog ignores the click outside altogether (the scrim stays, inert, so a tap there
   still lands on the dialog and not on the page).

   The top-layer container is what toplayer focuses on open, so it carries the dialog role
   and [label] (of the payload) as its accessible name. *)
let modal
  ?(box_attrs = [ Style.modal_box ])
  ?(persistent = Bonsai.return false)
  ?label
  value
  ~on_close
  ~content
  (local_ graph)
  : unit
  =
  let autoclose =
    Bonsai_web_toplayer.Autoclose.create
      ~close:on_close
      ~close_on_click_outside:
        (let%arr persistent in
         if persistent
         then Bonsai_web_toplayer.Close_on_click_outside.No
         else Yes_unless_target_is_popover)
      ~close_on_esc:(Bonsai.return true)
      graph
  in
  let (_ : unit Bonsai.t) =
    match%sub value with
    | Some v ->
      let attrs =
        let%arr v in
        let name =
          match label with
          | Some label -> [ A.create "aria-label" (label v) ]
          | None -> []
        in
        (A.create "role" "dialog" :: A.create "aria-modal" "true" :: name) @ box_attrs
      in
      Bonsai_web_toplayer.Modal.always_open
        ~attrs
        ~autoclose
        ~lock_body_scroll:(Bonsai.return true)
        ~content:(fun (local_ _graph) ->
          let%arr v and on_close and persistent in
          let scrim =
            N.div
              ~attrs:
                (Style.modal_scrim
                 :: A.create "aria-hidden" "true"
                 :: (if persistent then [] else [ A.on_click (fun _ -> on_close) ]))
              []
          in
          N.div ~attrs:[ Style.modal_layer ] [ scrim; content v ~close:on_close ])
        graph;
      Bonsai.return ()
    | None -> Bonsai.return ()
  in
  ()
;;

(* An inactive [match%sub] arm keeps its state, so a screen shown again would come back
   with its old dialogs, fields and tabs. Resetting everything under [f] as the arm
   deactivates (while nothing of it is on screen) gives it the Vue client's [v-if]
   lifecycle: a fresh start on every visit. *)
let reset_on_deactivate f (local_ graph) =
  let result, reset = Bonsai.with_model_resetter ~f graph in
  Bonsai.Edge.lifecycle ~on_deactivate:reset graph;
  result
;;

(* Upper-case what was typed where it was typed. Returning the upper-cased text alone
   would leave the model ("ABOB") different from the DOM ("aBOB"), and virtual_dom would
   then rewrite the input's value, which moves the caret to the end: an edit in the middle
   of the field would continue at its end. Rewriting the value here, with the selection
   put back, keeps the two equal. During an IME composition (which Android keyboards use
   for ordinary typing) neither is touched: a rewrite would break the composition, so the
   raw text goes to the model, keeping it equal to the DOM, and [upcase_composed]
   upper-cases the field and the model once the composition ends. *)
let upcase_target (ev : Js_of_ocaml.Dom_html.event Js_of_ocaml.Js.t) =
  let open Js_of_ocaml in
  Js.Opt.bind ev##.target Dom_html.CoerceTo.input
  |> Js.Opt.to_option
  |> Option.map ~f:(fun input ->
    let text = Js.to_string input##.value in
    let upper = String.uppercase text in
    if not (String.equal upper text)
    then (
      try
        let start = input##.selectionStart
        and end_ = input##.selectionEnd in
        input##.value := Js.string upper;
        input##setSelectionRange start end_
      with
      | _ -> ());
    upper)
;;

let upcase_input (ev : _ Js_of_ocaml.Js.t) text =
  let open Js_of_ocaml in
  let ev : Dom_html.event Js.t = Js.Unsafe.coerce ev in
  let composing =
    Js.Optdef.case
      (Js.Unsafe.get ev (Js.string "isComposing"))
      (fun () -> false)
      Js.to_bool
  in
  if composing
  then text
  else Option.value (upcase_target ev) ~default:(String.uppercase text)
;;

(* A [compositionend] listener (virtual_dom has no attribute for it), the way
   virtual_dom's own addEventListener-based hooks are built. *)
module Compositionend = A.Hooks.Make_js_of_ocaml (struct
    open Js_of_ocaml

    module Input = struct
      type t = Dom_html.event Js.t -> unit Effect.t

      let sexp_of_t (_ : t) = Sexp.Atom "<compositionend handler>"
      let combine f g ev = Effect.Many [ f ev; g ev ]
    end

    module State = struct
      type t = { mutable listener : Dom_html.event_listener_id }
    end

    let init f (element : Dom_html.element Js.t) =
      let handler =
        Dom.handler (fun ev ->
          Effect.Expert.handle_js_of_ocaml ev (f ev) ~on_exn:(fun exn ->
            Exn.reraise exn "Unhandled exception raised in effect");
          Js._true)
      in
      { State.listener =
          Dom_html.addEventListener
            element
            (Dom.Event.make "compositionend")
            handler
            Js._false
      }
    ;;

    let destroy _ (state : State.t) _ = Dom_html.removeEventListener state.listener

    let update ~old_input ~new_input state element =
      destroy old_input state element;
      state.State.listener <- (init new_input element).listener
    ;;

    let on_mount = `Do_nothing
  end)

(* the end of an IME composition: upper-case the field and the model *)
let upcase_composed ~on_input =
  Compositionend.create (fun ev ->
    match upcase_target ev with
    | Some upper -> on_input upper
    | None -> Effect.Ignore)
  |> A.create_hook "upcase-on-compositionend"
;;

let text_field
  ?(typ = "text")
  ?(placeholder = "")
  ?label
  ?autocomplete
  ?(uppercase = false)
  ?(attrs = [])
  ~value
  ~on_input
  ()
  =
  let label = Option.value label ~default:placeholder in
  let placeholder = if String.is_empty placeholder then label else placeholder in
  let hints =
    Option.value_map autocomplete ~default:[] ~f:(fun a -> [ A.create "autocomplete" a ])
    @
    if uppercase
    then
      [ Style.upper
      ; A.create "autocapitalize" "characters"
      ; A.create "autocorrect" "off"
      ; A.create "spellcheck" "false"
      ; upcase_composed ~on_input
      ]
    else []
  in
  let all =
    (Style.text_field :: hints)
    @ [ A.type_ typ
      ; A.placeholder placeholder
      ; A.value value
      ; A.on_input (fun ev s -> on_input (if uppercase then upcase_input ev s else s))
      ]
    @ attrs
  in
  let input = {%html|<input *{all} />|} in
  if String.is_empty label
  then input
  else
    (* the <label> around the input is what names it *)
    {%html|<label *{[ Style.field ]}>%{input}<span *{[ Style.field_label ]}>#{label}</span></label>|}
;;

(* the attributes that make an inline message announced when it appears *)
let alert_attrs = [ A.create "role" "alert"; A.create "aria-live" "polite" ]

(* Inline error text (named [error_text] to leave the [field_error] class accessor free).
   It is inserted when there is an error and removed when there is none, so a repeated
   error is a new alert and announced again. *)
let error_text error =
  if String.is_empty error
  then N.none
  else {%html|<div *{Style.field_error :: alert_attrs}>#{error}</div>|}
;;

(* A styled hover tooltip (toplayer), replacing bare [title=] attributes. It opens on
   pointer hover only: a tap does not open it (the light-dismiss popover is closed by the
   same tap), and it exposes nothing to assistive tech. Where the text explains an icon,
   use [explained] instead. *)
let tooltip_text (s : string) : Vdom.Attr.t =
  Bonsai_web_toplayer.tooltip ~show_delay:(Time_ns.Span.of_ms 200.) (N.text s)
;;

(* the primary pointer can hover (a mouse), as opposed to a touch screen *)
let can_hover () =
  let open Js_of_ocaml in
  Js.to_bool (Dom_html.window##matchMedia (Js.string "(hover: hover)"))##.matches
;;

(* An icon (or icon stack) that means something: an image named [label] (default: [text])
   for assistive tech, [text] in a tooltip on hover, and in a toast on a tap where there
   is no hover, since the tooltip cannot open there. *)
let explained ?label text =
  [ tooltip_text text
  ; A.create "role" "img"
  ; A.create "aria-label" (Option.value label ~default:text)
  ; A.on_click (fun _ ->
      if can_hover () then Effect.Ignore else eff (fun () -> Toast.show text))
  ]
;;

(* A Vuetify-style tab strip: one button per label, the [active]-index tab gets the
   underline indicator, and clicking tab [i] runs [on_select i]. [tab_attrs] are extra
   attributes added to every tab button (before the tab classes). It is a tablist named
   [label], its buttons tabs with [aria-selected]; [aria_labels] (by index) names tabs
   whose content does not (icon-only ones). Every tab stays in the Tab order, as before:
   there is no arrow-key roving focus. *)
let tab_strip ?(tab_attrs = []) ?(aria_labels = []) ?label ~active ~on_select labels =
  let tab_btn idx content =
    let name =
      match List.nth aria_labels idx with
      | Some name -> [ A.create "aria-label" name ]
      | None -> []
    in
    btn
      ~attrs:
        (tab_attrs
         @ [ A.create "role" "tab"
           ; A.create "aria-selected" (Bool.to_string (idx = active))
           ]
         @ name
         @ if idx = active then [ Style.tab; Style.tab_active ] else [ Style.tab ])
      ~on_click:(on_select idx)
      content
  in
  let tabs = List.mapi labels ~f:tab_btn in
  let list_attrs =
    Style.tabs
    :: A.create "role" "tablist"
    :: Option.value_map label ~default:[] ~f:(fun l -> [ A.create "aria-label" l ])
  in
  {%html|<div *{list_attrs}>*{tabs}</div>|}
;;

(* mailto feedback link, styled as a button (port of the Vue "Email"/"Send feedback" btns) *)
let feedback_link label =
  {%html|<a *{[ Style.btn; Style.mt_4 ]} href="mailto:avalon@shamm.as" target="_blank">%{fa "fas" "fa-envelope-square"} #{label}</a>|}
;;

(* ---- shared style-class accessors re-exported for use across component modules ----
   (the classes the helper functions above apply themselves, such as card, btn,
   text_field, the tab and the modal classes, stay internal). *)
let app = Style.app
let container = Style.container
let row = Style.row
let col = Style.col
let col6 = Style.col6
let wrap = Style.wrap
let center = Style.center
let center_v = Style.center_v
let start = Style.start
let fill = Style.fill
let spacer = Style.spacer
let ga_2 = Style.ga_2
let pt_2 = Style.pt_2
let pt_6 = Style.pt_6
let pt_8 = Style.pt_8
let mt_4 = Style.mt_4
let mt_6 = Style.mt_6
let pa_4 = Style.pa_4
let fw = Style.fw
let text_h4 = Style.text_h4
let text_h5 = Style.text_h5
let text_h6 = Style.text_h6
let caption = Style.caption
let label = Style.label
let subtitle = Style.subtitle
let title_bar = Style.title_bar
let primary = Style.primary
let success = Style.success
let danger = Style.danger
let cta_on_dark = Style.cta_on_dark
let outlined = Style.outlined
let actions = Style.actions
let tab_dark = Style.tab_dark
let li_prepend = Style.li_prepend
let li_mid = Style.li_mid
let li_title = Style.li_title
let li_append = Style.li_append
let li_label = Style.li_label
let field_error = Style.field_error
let welcome = Style.welcome
let layers_text = Style.layers_text
let layer_grow = Style.layer_grow
let layer_front = Style.layer_front
let spinner = Style.spinner
let spinner_lg = Style.spinner_lg
