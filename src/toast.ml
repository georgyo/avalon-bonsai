open! Core
open Js_of_ocaml

(** Minimal imperative toast, replacing vue-toastification. Appends a message node to
    [#toast-container] (top-center, declared and styled in [web/index.html]) and removes
    it after a timeout.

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

let show (message : string) : unit =
  let container = container () in
  let node = Dom_html.createDiv Dom_html.document in
  node##.className := Js.string "toast";
  node##.textContent := Js.some (Js.string message);
  promote container;
  Dom.appendChild container node;
  let remove () = Dom.removeChild container node in
  ignore
    (Dom_html.window##setTimeout (Js.wrap_callback remove) (Js.number_of_float 2500.))
;;

(* A dialog (or tooltip) opened while toasts are showing lands above them in the top
   layer; its [toggle] event is the cue to raise the container again. [toggle] does not
   bubble, hence a capture-phase listener on the document, installed once at startup. *)
let () =
  let doc = Dom_html.document in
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
