open! Core

(** OCaml side of [fake_backend.js], the harness's offline stand-in for the Firebase SDK
    and [fetch]. See that file for what the fakes do and how a test can script them. *)

(** Replace [globalThis.__fb] and [globalThis.fetch] with the fakes and create
    [globalThis.__harness]. Must run before [State.init], which snapshots the SDK. *)
val install : unit -> unit

(** Start a scene: clear the recorded calls and any response handler, and make [user] (a
    uid and an optional email) the fake auth service's current user. *)
val reset : user:(string * string option) option -> unit

(** [globalThis.__harness], for attaching further test hooks. *)
val handle : unit -> Js_of_ocaml.Js.Unsafe.any
