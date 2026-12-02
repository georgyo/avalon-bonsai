open! Core
open Js_of_ocaml

(** Low-level js_of_ocaml helpers for [fetch], the window/location, and reading fields out
    of plain JS objects. Firebase SDK bindings live in the {!Firebase} library. Only the
    helpers used by other modules are exposed. *)

(** An opaque JavaScript value. *)
type any = Js.Unsafe.any

val inject : 'a -> any
val is_nullish : any -> bool

(* readers *)

(** The readers check the JS type of what they read and raise [Failure] on a mismatch (a
    number where a string is expected, an object where an array is, a non-object handed to
    {!keys}, ...), so that malformed remote data fails at the parse and not at some later
    use of the value. The [field_*] variants return their default for a missing, [null] or
    [undefined] field and check anything else. Booleans are lenient: {!to_bool} is JS
    truthiness. So is {!get}, which checks nothing: on a string or number it yields
    [undefined], so a primitive where a sub-object is expected reads as a sub-object with
    every field missing (each [field_*] gives its default), while on [null] or [undefined]
    it raises a JS [TypeError]. *)

val get : any -> string -> any
val to_bool : any -> bool
val to_list : any -> any list
val keys : any -> string list
val field_string : ?default:string -> any -> string -> string
val field_string_opt : any -> string -> string option
val field_int : ?default:int -> any -> string -> int
val field_float : ?default:float -> any -> string -> float
val field_bool : ?default:bool -> any -> string -> bool
val field_str_list : any -> string -> string list

(* builders (OCaml -> JS) *)
val obj : (string * any) list -> any
val null_value : any
val of_string : string -> any
val of_bool : bool -> any
val of_int : int -> any
val of_str_list : string list -> any

(* fetch *)

(** What came back from a {!fetch_json} request, whatever its status. *)
type response =
  { ok : bool (** [Response.ok]: the status is 2xx. *)
  ; status : int
  ; status_text : string (** Always [""] over HTTP/2 and HTTP/3. *)
  ; body : any option
  (** The body parsed as JSON; [None] when it is empty, not JSON, or JSON [null]. *)
  }

(** Why a {!fetch_json} request produced no response at all. *)
type fetch_failure =
  | Timed_out (** Nothing (or not all of the body) arrived within [timeout_ms]. *)
  | Unreachable (** The browser rejected the request: offline, DNS, CORS, reset. *)

(** [fetch_json ?opts ~timeout_ms url] — the single raw Fetch-API call site. Sends the
    request ([opts] are the fields of the fetch init object) and reads the response body
    as JSON. Exactly one of the callbacks runs, exactly once, and no later than
    [timeout_ms] after the call: the deadline covers the headers and the body read, and a
    request still pending when it passes is aborted and reported as [Timed_out]. *)
val fetch_json
  :  ?opts:(string * any) list
  -> timeout_ms:float
  -> string
  -> on_ok:(response -> unit)
  -> on_err:(fetch_failure -> unit)
  -> unit

(* window / location *)
val window_origin : unit -> string
val window_href : unit -> string
val set_document_title : string -> unit
val replace_state_to_pathname : unit -> unit
val reload_page : unit -> unit

(** [set_timeout ~ms f] schedules [f] to run once after [ms] milliseconds and returns a
    cancel function ([clearTimeout]; safe to call after the timer fired). *)
val set_timeout : ms:float -> (unit -> unit) -> unit -> unit

(** [url_get_param name] is the decoded GET argument [name] of the URL as it is now — not
    as it was at startup, so an argument removed by {!replace_state_to_pathname} is gone. *)
val url_get_param : string -> string option
