open! Core
open Avalon_core

let classify_all = List.map ~f:Email.classify

let%test_unit "classify rejects what is not shaped like an address" =
  let inputs =
    [ ""
    ; "a@b"
    ; "a b@c.d"
    ; " a@b.c"
    ; "a@b.c "
    ; "a@c.d\n"
    ; "a@c .d"
    ; "a@@c.d"
    ; "a@b.c@gmail.com"
    ; "@c.d"
    ; "a@.d"
    ; "a@c."
    ; "a@.."
    ]
  in
  [%test_result: Email.t list]
    (classify_all inputs)
    ~expect:(List.map inputs ~f:(fun _ -> Email.Invalid))
;;

let%test_unit "classify short-circuits the big providers, case-sensitively" =
  [%test_result: Email.t list]
    (classify_all
       [ "x@gmail.com"
       ; "alice+x@gmail.com"
       ; "x@live.com"
       ; "x@GMAIL.com"
       ; "x@corp.example"
       ; "a@.b.c"
       ; "a@b..c"
       ])
    ~expect:
      [ Whitelisted
      ; Whitelisted
      ; Whitelisted
      ; Needs_check "GMAIL.com"
      ; Needs_check "corp.example"
      ; Needs_check ".b.c"
      ; Needs_check "b..c"
      ]
;;

(* Characters are judged decoded, not by byte. "à", "Š" and "Р" all contain the byte 0xA0
   in UTF-8, which a byte-wise [\s] reads as a no-break space; the real Unicode spaces are
   multi-byte and slip past one. *)
let%test_unit "classify judges non-ASCII input by character" =
  [%test_result: Email.t list]
    (classify_all
       [ "\u{e0}@gmail.com"
       ; "ren\u{e0}@example.com"
       ; "\u{160}tefan@example.sk"
       ; "user@citt\u{e0}.it"
       ; "\u{420}\u{43e}\u{43c}\u{430}\u{43d}@example.ru"
       ; "\u{1f600}@gmail.com"
       ; "a\u{a0}@gmail.com"
       ; "a\u{3000}b@c.d"
       ; "a\u{2003}b@c.d"
       ; "\u{feff}a@b.c"
       ; "a@b.c\u{2028}"
       ])
    ~expect:
      [ Whitelisted
      ; Needs_check "example.com"
      ; Needs_check "example.sk"
      ; Needs_check "citt\u{e0}.it"
      ; Needs_check "example.ru"
      ; Whitelisted
      ; Invalid
      ; Invalid
      ; Invalid
      ; Invalid
      ; Invalid
      ]
;;

(* Differential test against the original client. Every string of up to five tokens, by
   length and then in token order, was classified in node with the Vue code
   ([/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s)], then [WHITELIST.includes(s.split('@')[1])]);
   the per-class counts and a rolling hash of the class sequence are pinned here. *)
let%test_unit "classify agrees with the original regexp on 111,111 token strings" =
  let tokens =
    [ "a"; "."; "@"; " "; "\t"; "\u{e0}"; "\u{a0}"; "\u{2003}"; "gmail.com"; "\n" ]
  in
  let counts = Array.create ~len:3 0 in
  let hash = ref 0 in
  let rec go prefix depth =
    if depth = 0
    then (
      let code =
        match Email.classify prefix with
        | Invalid -> 0
        | Whitelisted -> 1
        | Needs_check _ -> 2
      in
      counts.(code) <- counts.(code) + 1;
      hash := ((!hash * 31) + code) % 1_000_000_007)
    else List.iter tokens ~f:(fun token -> go (prefix ^ token) (depth - 1))
  in
  for len = 0 to 5 do
    go "" len
  done;
  [%test_result: int list * int]
    (Array.to_list counts, !hash)
    ~expect:([ 110703; 84; 324 ], 281794874)
;;
