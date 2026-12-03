open! Core
open Js_of_ocaml

type js_string = Js.js_string Js.t

external install : unit -> unit = "avalon_harness_install"
external reset : js_string Js.opt -> js_string Js.opt -> unit = "avalon_harness_reset"

let reset ~user =
  match user with
  | None -> reset Js.null Js.null
  | Some (uid, email) ->
    reset (Js.some (Js.string uid)) (Js.Opt.option (Option.map email ~f:Js.string))
;;

let handle () = Js.Unsafe.get Js.Unsafe.global (Js.string "__harness")
