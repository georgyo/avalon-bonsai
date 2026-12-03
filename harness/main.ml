open! Core
open Js_of_ocaml

(** The offline scene harness: the real application UI, mounted on fabricated models.

    It starts the app exactly as [bin/main.ml] does, but first swaps the Firebase SDK and
    [fetch] for the offline fakes in [fake_backend.js], so the page never opens a
    connection and no Firebase callback ever writes the model. The model is set from the
    scene table in {!Scenes} instead:

    - [index.html?scene=NAME] opens a scene directly;
    - [__scene("NAME")] switches scene on a loaded page (state local to a component, such
      as a selected tab, carries over as it would across snapshots while its screen stays
      up, and starts afresh with a scene on another screen, as in the app; reload for a
      clean slate);
    - [__scenes()] lists the scene names, and [__harness.scenes] their descriptions;
    - [__harness.calls] and [__harness.respond] observe and script the backend calls the
      UI attempts (see [fake_backend.js]); [__harness.toast(text)] shows a toast, and
      [__harness.toast(text, "error")] an error toast.

    tests/e2e/fixture.cjs walks every scene with Playwright; tests/e2e/README.md has the
    details. *)

let global = Js.Unsafe.global

let js_error msg =
  Js_error.raise_ (Js_error.of_error (new%js Js.error_constr (Js.string msg)))
;;

let show name =
  match Scenes.find name with
  | Some scene ->
    Fake_backend.reset
      ~user:(Option.map scene.model.user ~f:(fun user -> user.uid, user.email));
    State.For_testing.set_model scene.model
  | None ->
    js_error
      (sprintf
         "unknown scene \"%s\"; the scenes are: %s"
         name
         (String.concat ~sep:", " (List.map Scenes.all ~f:(fun s -> s.name))))
;;

let () =
  Fake_backend.install ();
  let names () = Js.array (Array.of_list_map Scenes.all ~f:(fun s -> Js.string s.name)) in
  let descriptions =
    Js.array
      (Array.of_list_map Scenes.all ~f:(fun s ->
         object%js
           val name = Js.string s.name
           val description = Js.string s.description
         end))
  in
  let harness = Fake_backend.handle () in
  Js.Unsafe.set harness (Js.string "scenes") descriptions;
  Js.Unsafe.set
    harness
    (Js.string "toast")
    (* arity 2: a call with the text alone passes [undefined] as the kind *)
    (Js.Unsafe.callback_with_arity 2 (fun text (kind : Js.js_string Js.t Js.Optdef.t) ->
       let kind =
         match Js.Optdef.to_option kind with
         | Some kind when String.equal (Js.to_string kind) "error" -> `Error
         | _ -> `Info
       in
       Toast.show ~kind (Js.to_string text)));
  Js.Unsafe.set global (Js.string "__scenes") (Js.wrap_callback names);
  Js.Unsafe.set
    global
    (Js.string "__scene")
    (Js.wrap_callback (fun name ->
       show (Js.to_string name);
       Js._true));
  Option.iter (Ffi.url_get_param "scene") ~f:show;
  Avalon_components.View.run_app ()
;;
