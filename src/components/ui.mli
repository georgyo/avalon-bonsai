open! Core
open Bonsai_web
open Avalon_core
open Types

(** Shared UI foundation: generic node-building helpers and the cross-component style
    vocabulary. Component-specific styling lives in each component module instead. *)

(* ---- effect / formatting helpers ---- *)
val run : unit Effect.t -> unit
val eff : (unit -> unit) -> unit Effect.t
val textf : ('a, unit, string, Vdom.Node.t) format4 -> 'a

(** Runs [e] on the keydown of Enter, ignoring auto-repeats and the Enter that commits an
    IME composition. *)
val on_enter : unit Effect.t -> Vdom.Attr.t

(* ---- node builders ---- *)
val div : ?attrs:Vdom.Attr.t list -> Vdom.Node.t list -> Vdom.Node.t
val spanc : ?attrs:Vdom.Attr.t list -> Vdom.Node.t list -> Vdom.Node.t
val card : ?attrs:Vdom.Attr.t list -> Vdom.Node.t list -> Vdom.Node.t
val card_title : ?attrs:Vdom.Attr.t list -> Vdom.Node.t list -> Vdom.Node.t
val card_text : ?attrs:Vdom.Attr.t list -> Vdom.Node.t list -> Vdom.Node.t

(** A button. [loading] (default [false]) disables it and puts a spinner before its label;
    [disabled] (default [false]) only disables it. [busy] (default [false]) shows the
    spinner too and ignores clicks, but leaves the button focusable ([aria-disabled] and
    [aria-busy] instead of [disabled]): for a button that opens a dialog, so that the
    dialog's close can still return the keyboard focus to it while the request it
    confirmed is on its way. *)
val btn
  :  ?attrs:Vdom.Attr.t list
  -> ?disabled:bool
  -> ?loading:bool
  -> ?busy:bool
  -> on_click:unit Effect.t
  -> Vdom.Node.t list
  -> Vdom.Node.t

(** The content card of a dialog ({!modal}): [title] in a title bar ([title_attrs]
    replaces its default style, e.g. for a tinted bar), [body] as its text, and [actions]
    (its buttons) in a row at the end. *)
val dialog
  :  ?title_attrs:Vdom.Attr.t list
  -> title:Vdom.Node.t list
  -> actions:Vdom.Node.t list
  -> Vdom.Node.t list
  -> Vdom.Node.t

(** [fa kind name] is a Font Awesome icon ([fa "fas" "fa-user"]). It is hidden from
    assistive tech ([aria-hidden]), as decoration beside a text label, unless [label] is
    given: then it is an image with that accessible name. An icon-only button needs an
    [aria-label] of its own instead (see [icon_button]). [fixed_width] (default [false])
    gives every icon the same width, for icons in a column. [attrs] are added to the [<i>]
    (e.g. [layer_grow]). *)
val fa
  :  ?color:string
  -> ?fixed_width:bool
  -> ?label:string
  -> ?attrs:Vdom.Attr.t list
  -> string
  -> string
  -> Vdom.Node.t

(** A button that shows only [icon] (e.g. [fa "fas" "fa-xmark"]), named [label] for
    assistive tech and voice control ("Kick BOB"). [attrs] are added after the [icon_btn]
    class and the name. [busy] is {!btn}'s, with the spinner in place of the icon. *)
val icon_button
  :  ?attrs:Vdom.Attr.t list
  -> ?disabled:bool
  -> ?busy:bool
  -> label:string
  -> on_click:unit Effect.t
  -> Vdom.Node.t
  -> Vdom.Node.t

(** The good/evil team icon, labelled "Good team" / "Evil team". *)
val team_icon : team -> Vdom.Node.t

val fa_layers : ?attrs:Vdom.Attr.t list -> Vdom.Node.t list -> Vdom.Node.t

(** A centered, dimmed, focus-trapped, Esc/click-outside-closable modal (toplayer), shown
    while [value] is [Some]. Portaled into the browser's top layer, so it returns [unit]
    rather than a node to splice into the tree; closing runs [on_close] (which typically
    clears the same [value] option). [content] receives the [Some] payload and a [~close]
    effect for its own buttons. [box_attrs] styles the top-layer container itself
    (defaults to a centered box; pass something else for e.g. a bottom sheet).

    The container gets [role="dialog"] and [aria-modal], and [label] computes its
    accessible name from the payload (what a screen reader announces when the dialog
    opens): pass it for every dialog. A click outside closes the dialog, also on touch
    WebKit (the dialog renders its own scrim to catch it), except a click on another
    top-layer element such as a toast. A [persistent] dialog (default [false]) is not
    closed by a click outside, only by Esc and its own [~close] buttons: for a dialog that
    must be acknowledged, so give it one. *)
val modal
  :  ?box_attrs:Vdom.Attr.t list
  -> ?persistent:bool Bonsai.t
  -> ?label:('a -> string)
  -> 'a option Bonsai.t
  -> on_close:unit Effect.t Bonsai.t
  -> content:('a -> close:unit Effect.t -> Vdom.Node.t)
  -> local_ Bonsai.graph
  -> unit

(** [f], with all of its state (fields, open dialogs, [on_change] memories...) reset to
    the initial values whenever it deactivates. Wrap a [match%sub] arm in it to get a Vue
    [v-if]: an inactive arm otherwise keeps its state, and comes back with it. *)
val reset_on_deactivate
  :  (local_ Bonsai.graph -> 'a Bonsai.t)
  -> local_ Bonsai.graph
  -> 'a Bonsai.t

(** A filled text input. [attrs] are added last on the [<input>].

    It is shown with a visible label, [label] (default: [placeholder]), that rests in the
    empty field and floats up once there is focus or text; the [<label>] element names the
    input. The [placeholder] attribute (default: [label]) is kept, but not shown. With
    neither, a bare input.

    [autocomplete] sets the [autocomplete] hint ("email", "nickname", "off", ...).
    [uppercase] (default [false]) shows the text in capitals, asks on-screen keyboards for
    capitals without autocorrection, and passes [on_input] the text upper-cased, without
    moving the caret. *)
val text_field
  :  ?typ:string
  -> ?placeholder:string
  -> ?label:string
  -> ?autocomplete:string
  -> ?uppercase:bool
  -> ?attrs:Vdom.Attr.t list
  -> value:string
  -> on_input:(string -> unit Effect.t)
  -> unit
  -> Vdom.Node.t

(** An inline error message ([N.none] for [""]), announced by screen readers when it
    appears. *)
val error_text : string -> Vdom.Node.t

(** [role="alert"] with a polite [aria-live]: what makes a message that is inserted into
    the page announced (as [error_text] does). *)
val alert_attrs : Vdom.Attr.t list

(** A styled hover tooltip attribute (toplayer), for use in place of a bare [title=]
    attribute. It opens on pointer hover only, not on a tap, and is not exposed to
    assistive tech: to explain an icon, use {!explained}. *)
val tooltip_text : string -> Vdom.Attr.t

(** The attributes of an icon (or {!fa_layers} stack) that carries meaning, explained by
    [text]: an image named [label] (default: [text]) for assistive tech, with [text] in a
    tooltip on hover and in a toast when it is tapped on a device without hover. Keep it
    out of a [<label>]: a tap there would also toggle the labelled control. *)
val explained : ?label:string -> string -> Vdom.Attr.t list

(** A Vuetify-style tab strip: one button per label, the [active]-index tab gets the
    underline indicator, and clicking tab [i] runs [on_select i]. [tab_attrs] are extra
    attributes added to every tab button (before the tab classes).

    For assistive tech it is a [tablist] named [label] (pass it: "Missions"), each button
    a [tab] whose [aria-selected] follows [active]. [aria_labels], matched by index, names
    the tabs whose content does not, e.g. icon-only tabs ("Mission 1: succeeded"); missing
    entries leave the content as the name. *)
val tab_strip
  :  ?tab_attrs:Vdom.Attr.t list
  -> ?aria_labels:string list
  -> ?label:string
  -> active:int
  -> on_select:(int -> unit Effect.t)
  -> Vdom.Node.t list list
  -> Vdom.Node.t

(** A button-styled [mailto:] link to the maintainers, labelled [label]. *)
val feedback_link : string -> Vdom.Node.t

(* ---- shared style-class accessors ---- *)
val app : Vdom.Attr.t
val container : Vdom.Attr.t
val row : Vdom.Attr.t
val col : Vdom.Attr.t
val col6 : Vdom.Attr.t
val wrap : Vdom.Attr.t
val center : Vdom.Attr.t
val center_v : Vdom.Attr.t
val start : Vdom.Attr.t
val fill : Vdom.Attr.t
val spacer : Vdom.Attr.t
val ga_2 : Vdom.Attr.t
val pt_2 : Vdom.Attr.t
val pt_6 : Vdom.Attr.t
val pt_8 : Vdom.Attr.t
val mt_4 : Vdom.Attr.t
val mt_6 : Vdom.Attr.t
val pa_4 : Vdom.Attr.t
val fw : Vdom.Attr.t
val text_h4 : Vdom.Attr.t
val text_h5 : Vdom.Attr.t
val text_h6 : Vdom.Attr.t
val caption : Vdom.Attr.t
val label : Vdom.Attr.t
val subtitle : Vdom.Attr.t
val title_bar : Vdom.Attr.t
val primary : Vdom.Attr.t
val success : Vdom.Attr.t
val danger : Vdom.Attr.t
val cta_on_dark : Vdom.Attr.t
val outlined : Vdom.Attr.t
val actions : Vdom.Attr.t
val tab_dark : Vdom.Attr.t
val li_prepend : Vdom.Attr.t
val li_mid : Vdom.Attr.t
val li_title : Vdom.Attr.t
val li_append : Vdom.Attr.t
val li_label : Vdom.Attr.t
val field_error : Vdom.Attr.t
val welcome : Vdom.Attr.t
val layers_text : Vdom.Attr.t

(** In a {!fa_layers} stack: [layer_grow] draws an icon (a ring, a disc) around the
    others, 1.8x their size without changing the layout; the layers that go over it need
    [layer_front], or it paints above them. *)
val layer_grow : Vdom.Attr.t

val layer_front : Vdom.Attr.t
val spinner : Vdom.Attr.t
val spinner_lg : Vdom.Attr.t
