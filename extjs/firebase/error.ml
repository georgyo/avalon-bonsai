open Js_of_ocaml

type t = Internal.any

let of_any (e : Js.Unsafe.any) : t = e

(* A rejection value need not be a FirebaseError — a plain string (or anything else) can
   be thrown/rejected too, and defaulting to "" would show users empty toasts. Fall back
   from the [message] field (when it is a non-empty string) to a [String()] coercion, and
   finally to a fixed text. An object without a usable [message] coerces to
   "[object Object]", which tells a user no more than the fixed text does. *)
let message (e : t) : string =
  if Internal.is_nullish e
  then "unknown error"
  else (
    match Internal.field_string_opt e "message" with
    | Some m when String.length m > 0 -> m
    | Some _ | None ->
      let coerced =
        Js.Unsafe.fun_call
          (Js.Unsafe.get Js.Unsafe.global (Internal.str "String"))
          [| Internal.inject e |]
      in
      let s = Js.to_string (Js.Unsafe.coerce coerced) in
      if String.length s = 0 || String.starts_with ~prefix:"[object " s
      then "unknown error"
      else s)
;;

(* [null]/[undefined] have no properties at all: reading [code] off them is a TypeError,
   so guard like [message] does. *)
let code (e : t) : string =
  if Internal.is_nullish e then "" else Internal.field_string e "code"
;;
