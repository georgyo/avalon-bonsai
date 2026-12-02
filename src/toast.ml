open! Core
open Js_of_ocaml

(** Minimal imperative toast, replacing vue-toastification. Appends a message node to
    [#toast-container] (top-center, declared and styled in [web/index.html]) and removes
    it after a timeout, or when an error toast is clicked.

    The container is a [popover=manual] element: opened, it sits in the browser's top
    layer, the only place that paints above the toplayer dialogs and their backdrop. It is
    also the page's one live region, so screen readers announce each toast as it is added.
    [Dom_html] has no bindings for the Popover API, hence the few [Js.Unsafe] calls. *)

let container_id = "toast-container"

let container () : Dom_html.element Js.t =
  let doc = Dom_html.document in
  Js.Opt.case
    (doc##getElementById (Js.string container_id))
    (fun () ->
      (* a host page without the static container: recreate it as index.html declares it *)
      let c = Dom_html.createDiv doc in
      c##.id := Js.string container_id;
      List.iter
        [ "popover", "manual"
        ; "role", "status"
        ; "aria-live", "polite"
        ; "aria-atomic", "false"
        ]
        ~f:(fun (name, value) -> c##setAttribute (Js.string name) (Js.string value));
      Dom.appendChild doc##.body c;
      (c :> Dom_html.element Js.t))
    Fn.id
;;

(* Put the container at the end of the top layer, above every dialog open right now. A
   popover is stacked in the order it was opened, so one that is already open has to be
   closed and reopened to get there; the container's [display] does not depend on being
   open, so that is invisible and does not restart the toasts' entry animation. Without
   the Popover API (or if the browser refuses) the toasts still show, below any dialog. *)
let promote (container : Dom_html.element Js.t) =
  let has name = Js.Optdef.test (Js.Unsafe.get container (Js.string name)) in
  if has "showPopover" && has "hidePopover"
  then (
    try
      let is_open : bool =
        Js.to_bool
          (Js.Unsafe.meth_call
             container
             "matches"
             [| Js.Unsafe.inject (Js.string ":popover-open") |])
      in
      let other_popover_open =
        Js.Opt.test
          (Dom_html.document##querySelector
             (Js.string (sprintf ":popover-open:not(#%s)" container_id)))
      in
      if not is_open
      then (Js.Unsafe.meth_call container "showPopover" [||] : unit)
      else if other_popover_open
      then (
        (Js.Unsafe.meth_call container "hidePopover" [||] : unit);
        (Js.Unsafe.meth_call container "showPopover" [||] : unit))
    with
    | _ -> ())
;;

(* Idempotent: a toast can be evicted or clicked away before its timer fires. *)
let remove (node : #Dom.node Js.t) =
  Js.Opt.iter node##.parentNode (fun parent -> Dom.removeChild parent node)
;;

(* as vue-toastification was configured (maxToasts: 3) *)
let max_toasts = 3
let notice_lifetime_ms = 2500.

(* An error has to be read, and is usually longer than "BOB joined the lobby": about 15
   characters a second on top of a reaction time, at least 5 s, and no more than 10 s. *)
let error_lifetime_ms message =
  Float.clamp_exn
    (1500. +. (70. *. Float.of_int (String.length message)))
    ~min:5000.
    ~max:10000.
;;

(* Keep the stack to [max_toasts] by dropping the oldest toast, but an event notice before
   an error: a burst of "X left the lobby" must not push out the one message that says an
   action failed. *)
let rec make_room (container : Dom_html.element Js.t) =
  if container##.childNodes##.length >= max_toasts
  then (
    let oldest_notice =
      container##querySelector (Js.string ".toast:not(.toast-error)")
      |> Js.Opt.to_option
      |> Option.map ~f:(fun el -> (el :> Dom.node Js.t))
    in
    match Option.first_some oldest_notice (Js.Opt.to_option container##.firstChild) with
    | None -> ()
    | Some oldest ->
      remove oldest;
      make_room container)
;;

let show ?(kind = `Info) (message : string) : unit =
  let container = container () in
  make_room container;
  let node = Dom_html.createDiv Dom_html.document in
  let lifetime_ms =
    match kind with
    | `Info ->
      node##.className := Js.string "toast";
      notice_lifetime_ms
    | `Error ->
      node##.className := Js.string "toast toast-error";
      (* The page-wide listener below dismisses it. This one is there because WebKit only
         turns a tap into a click on an element that listens for clicks itself. *)
      node##.onclick
      := Dom_html.handler (fun _ ->
           remove node;
           Js._true);
      error_lifetime_ms message
  in
  node##.textContent := Js.some (Js.string message);
  promote container;
  Dom.appendChild container node;
  ignore
    (Dom_html.window##setTimeout
       (Js.wrap_callback (fun () -> remove node))
       (Js.number_of_float lifetime_ms))
;;

(* Two page-wide listeners, installed when the program starts.

   Dismissal: a click on an error toast (the only kind that takes pointer events, see
   index.html) removes it. The listener is on [window] in the capture phase and stops the
   event there, because that is where toplayer listens for "a click outside the dialog":
   registered before any dialog exists, it runs first, so dismissing a toast shown over a
   dialog does not close the dialog underneath as well.

   Stacking: a dialog (or tooltip) opened while toasts are showing lands above them in the
   top layer; its [toggle] event is the cue to raise the container again. [toggle] does
   not bubble, hence a capture-phase listener on the document. *)
let () =
  let doc = Dom_html.document in
  let (_ : Dom_html.event_listener_id) =
    Dom_html.addEventListener
      Dom_html.window
      Dom_html.Event.click
      (Dom_html.handler (fun ev ->
         let toast =
           Js.Opt.bind ev##.target (fun target ->
             target##closest (Js.string (sprintf "#%s .toast-error" container_id)))
         in
         Js.Opt.iter toast (fun toast ->
           (Js.Unsafe.meth_call ev "stopImmediatePropagation" [||] : unit);
           remove toast);
         Js._true))
      Js._true
  in
  let (_ : Dom_html.event_listener_id) =
    Dom_html.addEventListener
      doc
      (Dom.Event.make "toggle")
      (Dom_html.handler (fun (ev : Dom_html.event Js.t) ->
         let opened =
           Js.Optdef.case
             (Js.Unsafe.get ev (Js.string "newState"))
             (fun () -> false)
             (fun state -> String.equal (Js.to_string state) "open")
         in
         if opened
         then
           Js.Opt.iter
             (doc##getElementById (Js.string container_id))
             (fun container ->
               let is_container =
                 Js.Opt.case ev##.target (Fn.const false) (fun target ->
                   phys_equal (target :> Dom.node Js.t) (container :> Dom.node Js.t))
               in
               if (not is_container) && Js.to_bool container##hasChildNodes
               then promote container);
         Js._true))
      Js._true
  in
  ()
;;
