open! Core
open Js_of_ocaml

(** Low-level js_of_ocaml helpers for [fetch], promises, the window/location, and for
    reading fields out of plain JS objects returned by Firestore. The Firebase SDK
    bindings themselves live in the {!Firebase} library. *)

type any = Js.Unsafe.any

let inject = Js.Unsafe.inject
let str = Js.string

(* ---- null / undefined ---- *)

let is_nullish : any -> bool =
  let f = Js.Unsafe.js_expr "(function(x){return x===undefined||x===null;})" in
  fun v -> Js.to_bool (Js.Unsafe.fun_call f [| inject v |])
;;

(* ---- readers ---- *)

(* The readers check what they are handed. js_of_ocaml's own conversions do not: an
   unchecked [Js.to_string] of a number "succeeds" and hands back a value that blows up at
   its first use as a string, somewhere in a render, far from the [try] around the parse
   that was supposed to contain bad remote data. Raising here keeps the failure at the
   parse. *)

let get (obj : any) (key : string) : any = Js.Unsafe.get obj (str key)

(* [typeof], except that it tells [null] and arrays apart from other objects. *)
let type_name : any -> string =
  let f =
    Js.Unsafe.js_expr
      "(function(x){return x===null?'null':Array.isArray(x)?'array':typeof x;})"
  in
  fun v -> Js.to_string (Js.Unsafe.fun_call f [| inject v |])
;;

let expect ~(typ : string) (v : any) : unit =
  let actual = type_name v in
  if not (String.equal actual typ) then failwithf "Ffi: expected %s, got %s" typ actual ()
;;

let to_string (v : any) : string =
  expect ~typ:"string" v;
  Js.to_string (Js.Unsafe.coerce v)
;;

let to_float (v : any) : float =
  expect ~typ:"number" v;
  Js.float_of_number (Js.Unsafe.coerce v)
;;

(* Total, unlike [Int.of_float]: a NaN, infinite or out-of-range number (ints are 32-bit
   under js_of_ocaml) saturates instead of raising, so one bad counter — say a stat the UI
   only displays — cannot fail the parse of the whole document around it. *)
let to_int (v : any) : int = Avalon_core.Numeric.int_of_float_saturating (to_float v)

(* Booleans are the exception: coerced by truthiness, never rejected. A mission vote is
   stored exactly as some client sent it, and both the server ([!v]) and the original
   client read it by truthiness — one player posting a non-boolean vote must not make the
   lobby unparseable for everyone else in the game. *)
let to_bool : any -> bool =
  let f = Js.Unsafe.js_expr "(function(x){return !!x;})" in
  fun v -> Js.to_bool (Js.Unsafe.fun_call f [| inject v |])
;;

let to_list (v : any) : any list =
  if is_nullish v
  then []
  else (
    expect ~typ:"array" v;
    let len = to_int (get v "length") in
    List.init len ~f:(fun i -> Js.Unsafe.get v i))
;;

let keys (obj : any) : string list =
  if is_nullish obj
  then []
  else (
    expect ~typ:"object" obj;
    List.map
      (Array.to_list (Js.to_array (Js.object_keys (Js.Unsafe.coerce obj))))
      ~f:Js.to_string)
;;

let field_string ?(default = "") obj key =
  let v = get obj key in
  if is_nullish v then default else to_string v
;;

let field_string_opt obj key =
  let v = get obj key in
  if is_nullish v then None else Some (to_string v)
;;

let field_int ?(default = 0) obj key =
  let v = get obj key in
  if is_nullish v then default else to_int v
;;

let field_float ?(default = 0.) obj key =
  let v = get obj key in
  if is_nullish v then default else to_float v
;;

let field_bool ?(default = false) obj key =
  let v = get obj key in
  if is_nullish v then default else to_bool v
;;

let field_str_list obj key = to_list (get obj key) |> List.map ~f:to_string

(* ---- builders (OCaml -> JS) ---- *)

let obj (fields : (string * any) list) : any =
  Js.Unsafe.obj (List.map fields ~f:(fun (k, v) -> k, v) |> Array.of_list)
;;

let null_value : any = Js.Unsafe.inject Js.null
let of_string s : any = inject (str s)
let of_bool b : any = inject (Js.bool b)
let of_int i : any = inject (Js.number_of_float (Int.to_float i))
let of_str_list (l : string list) : any = inject (Js.array (Array.of_list_map l ~f:str))

(* ---- promises ---- *)

let promise_then (p : any) ~(on_ok : any -> unit) ~(on_err : any -> unit) : unit =
  let _ : any =
    Js.Unsafe.meth_call
      p
      "then"
      [| inject (Js.wrap_callback on_ok); inject (Js.wrap_callback on_err) |]
  in
  ()
;;

(* ---- window / location / url (typed js_of_ocaml DOM bindings) ---- *)

let window = Dom_html.window
let location = window##.location
let window_origin () : string = Js.to_string location##.origin
let window_href () : string = Js.to_string location##.href
let window_pathname () : string = Js.to_string location##.pathname
let set_document_title (title : string) : unit = window##.document##.title := str title

let replace_state_to_pathname () : unit =
  window##.history##replaceState Js.null (str "") (Js.some (str (window_pathname ())))
;;

let reload_page () : unit = ignore (Js.Unsafe.meth_call location "reload" [||] : any)

let set_timeout ~ms (f : unit -> unit) : unit -> unit =
  let id = Dom_html.window##setTimeout (Js.wrap_callback f) (Js.number_of_float ms) in
  fun () -> Dom_html.window##clearTimeout id
;;

(* ---- fetch ---- *)

type response =
  { ok : bool
  ; status : int
  ; status_text : string
  ; body : any option
  }

type fetch_failure =
  | Timed_out
  | Unreachable

(* The Fetch API has no typed binding in js_of_ocaml, so confine the one raw [fetch] call
   here.

   A fetch has no timeout of its own: on a connection that stalls instead of failing,
   neither the request promise nor the body read ever settles, and whatever the caller is
   showing in the meantime (a spinner, an optimistic "sent") stays up for good. So one
   deadline covers the whole exchange, headers and body. When it passes, the timer itself
   reports [Timed_out] — it does not wait for the browser to reject the aborted promise —
   and the request is aborted so the connection is released. [settle] makes whichever
   comes first, the deadline or the response, the only outcome reported; whatever arrives
   afterwards (the abort's own rejection, a late response) is dropped. *)
let fetch_json
  ?(opts = [])
  ~(timeout_ms : float)
  (url : string)
  ~(on_ok : response -> unit)
  ~(on_err : fetch_failure -> unit)
  : unit
  =
  let settled = ref false in
  let cancel_timer = ref (fun () -> ()) in
  let settle report =
    if not !settled
    then (
      settled := true;
      !cancel_timer ();
      report ())
  in
  (* Without AbortController (browsers older than any this app otherwise runs on) the
     deadline is still reported; the stalled request is merely left to the browser. *)
  let controller =
    let ctor = Js.Unsafe.get Js.Unsafe.global (str "AbortController") in
    if is_nullish ctor then None else Some (Js.Unsafe.new_obj ctor [||] : any)
  in
  let opts =
    match controller with
    | Some c -> ("signal", get c "signal") :: opts
    | None -> opts
  in
  cancel_timer
  := set_timeout ~ms:timeout_ms (fun () ->
       settle (fun () ->
         Option.iter controller ~f:(fun c ->
           ignore (Js.Unsafe.meth_call c "abort" [||] : any));
         on_err Timed_out));
  promise_then
    (Js.Unsafe.fun_call
       (Js.Unsafe.js_expr "fetch")
       [| inject (str url); inject (obj opts) |])
    ~on_err:(fun _ -> settle (fun () -> on_err Unreachable))
    ~on_ok:(fun resp ->
      let finish body =
        settle (fun () ->
          on_ok
            { ok = to_bool (get resp "ok")
            ; status = field_int resp "status"
            ; status_text = field_string resp "statusText"
            ; body
            })
      in
      promise_then
        (Js.Unsafe.meth_call resp "json" [||])
        ~on_err:(fun _ -> finish None)
        ~on_ok:(fun json -> finish (if is_nullish json then None else Some json)))
;;

(* A GET argument of the current URL, decoded. [location.search] is read on every call:
   [Url.Current.arguments] is a snapshot taken when the program starts, so it would still
   hold an argument that [replace_state_to_pathname] has since stripped from the URL.
   [Url.decode_arguments] is the decoder that snapshot is built with, and takes the query
   as the byte string [Js.to_bytestring] yields (the query of a URL is ASCII). *)
let url_get_param (name : string) : string option =
  let search = Js.to_bytestring location##.search in
  List.Assoc.find
    (Url.decode_arguments (String.chop_prefix_if_exists search ~prefix:"?"))
    name
    ~equal:String.equal
;;
