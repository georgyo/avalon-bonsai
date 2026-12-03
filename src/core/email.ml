open! Core

type t =
  | Invalid
  | Whitelisted
  | Needs_check of string
[@@deriving compare, sexp_of]

let whitelist = [ "gmail.com"; "yahoo.com"; "outlook.com"; "hotmail.com"; "live.com" ]

(* What [\s] matches in a JS regexp: ECMA-262's WhiteSpace (tab, VT, FF, U+FEFF and the
   Unicode space separators) plus its LineTerminator (LF, CR, U+2028, U+2029). *)
let is_js_whitespace (code_point : int) : bool =
  match code_point with
  | 0x09
  | 0x0A
  | 0x0B
  | 0x0C
  | 0x0D
  | 0x20
  | 0xA0
  | 0x1680
  | 0x2028
  | 0x2029
  | 0x202F
  | 0x205F
  | 0x3000
  | 0xFEFF -> true
  | c -> c >= 0x2000 && c <= 0x200A
;;

(* Decode rather than scan bytes: every whitespace character above is ASCII or encodes to
   bytes that also occur inside ordinary letters. Ill-formed input decodes to U+FFFD,
   which is not whitespace. *)
let has_whitespace (s : string) : bool =
  let rec go i =
    i < String.length s
    &&
    let decoded = Stdlib.String.get_utf_8_uchar s i in
    is_js_whitespace (Stdlib.Uchar.to_int (Stdlib.Uchar.utf_decode_uchar decoded))
    || go (i + Stdlib.Uchar.utf_decode_length decoded)
  in
  go 0
;;

(* [[^\s@]+\.[^\s@]+]: some dot with at least one character on each side. *)
let has_inner_dot (domain : string) : bool =
  let last = String.length domain - 1 in
  String.existsi domain ~f:(fun i c -> Char.equal c '.' && i > 0 && i < last)
;;

let classify (email : string) : t =
  if has_whitespace email
  then Invalid
  else (
    match String.split email ~on:'@' with
    | [ local; domain ] when (not (String.is_empty local)) && has_inner_dot domain ->
      if List.mem whitelist domain ~equal:String.equal
      then Whitelisted
      else Needs_check domain
    | _ -> Invalid)
;;
