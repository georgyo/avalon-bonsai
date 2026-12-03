open! Core

(* web/index.html allows its inline style element and startup script in its
   Content-Security-Policy by their SHA-256. Editing either without updating the policy
   would make every browser drop it silently (the page's global CSS, or the whole app):
   check that the policy names the hash of each inline block. *)

(* SHA-256 (FIPS 180-4) on OCaml's 63-bit ints, masked to 32 bits: no dependency for a
   test helper. *)
let sha256 (message : string) : string =
  (* the round constants: the first 32 fractional bits of the square roots of the first 8
     primes (initial hash) and of the cube roots of the first 64 (k) *)
  let primes =
    List.filter (List.range 2 312) ~f:(fun n ->
      List.for_all (List.range 2 n) ~f:(fun d -> d * d > n || n % d <> 0))
  in
  let fraction_bits root p =
    let x = root (Float.of_int p) in
    Float.to_int ((x -. Float.round_down x) *. 4294967296.)
  in
  let k = Array.of_list_map primes ~f:(fraction_bits Stdlib.Float.cbrt) in
  let h = Array.of_list_map (List.take primes 8) ~f:(fraction_bits Float.sqrt) in
  let mask = 0xffffffff in
  let rotr x n = (x lsr n) lor (x lsl (32 - n)) land mask in
  let length = String.length message in
  (* the message, a 1 bit, zeros, and the length in bits as 64 bits big-endian *)
  let padded_length = (length + 9 + 63) / 64 * 64 in
  let padded = Bytes.make padded_length '\000' in
  Bytes.From_string.blit ~src:message ~src_pos:0 ~dst:padded ~dst_pos:0 ~len:length;
  Bytes.set padded length '\x80';
  for i = 0 to 7 do
    Bytes.set
      padded
      (padded_length - 1 - i)
      (Char.of_int_exn (((length * 8) lsr (8 * i)) land 0xff))
  done;
  let w = Array.create ~len:64 0 in
  for block = 0 to (padded_length / 64) - 1 do
    for t = 0 to 15 do
      let byte i = Char.to_int (Bytes.get padded ((block * 64) + (t * 4) + i)) in
      w.(t) <- (byte 0 lsl 24) lor (byte 1 lsl 16) lor (byte 2 lsl 8) lor byte 3
    done;
    for t = 16 to 63 do
      let s0 = rotr w.(t - 15) 7 lxor rotr w.(t - 15) 18 lxor (w.(t - 15) lsr 3) in
      let s1 = rotr w.(t - 2) 17 lxor rotr w.(t - 2) 19 lxor (w.(t - 2) lsr 10) in
      w.(t) <- (w.(t - 16) + s0 + w.(t - 7) + s1) land mask
    done;
    let v = Array.copy h in
    for t = 0 to 63 do
      let a, b, c, d, e, f, g, hh =
        v.(0), v.(1), v.(2), v.(3), v.(4), v.(5), v.(6), v.(7)
      in
      let s1 = rotr e 6 lxor rotr e 11 lxor rotr e 25 in
      let ch = e land f lxor (lnot e land mask land g) in
      let t1 = (hh + s1 + ch + k.(t) + w.(t)) land mask in
      let s0 = rotr a 2 lxor rotr a 13 lxor rotr a 22 in
      let maj = a land b lxor (a land c) lxor (b land c) in
      let t2 = (s0 + maj) land mask in
      v.(7) <- g;
      v.(6) <- f;
      v.(5) <- e;
      v.(4) <- (d + t1) land mask;
      v.(3) <- c;
      v.(2) <- b;
      v.(1) <- a;
      v.(0) <- (t1 + t2) land mask
    done;
    Array.iteri h ~f:(fun i x -> h.(i) <- (x + v.(i)) land mask)
  done;
  String.init 32 ~f:(fun i ->
    Char.of_int_exn ((h.(i / 4) lsr (24 - (8 * (i % 4)))) land 0xff))
;;

let base64 (s : string) : string =
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" in
  let buf = Buffer.create ((String.length s + 2) / 3 * 4) in
  let byte i = if i < String.length s then Char.to_int s.[i] else 0 in
  let rec go i =
    if i < String.length s
    then (
      let n = (byte i lsl 16) lor (byte (i + 1) lsl 8) lor byte (i + 2) in
      for j = 0 to 3 do
        if i + j <= String.length s
        then Buffer.add_char buf alphabet.[(n lsr (18 - (6 * j))) land 63]
        else Buffer.add_char buf '='
      done;
      go (i + 3))
  in
  go 0;
  Buffer.contents buf
;;

let csp_source body = sprintf "'sha256-%s'" (base64 (sha256 body))

let%test_unit "sha256 and base64 match the FIPS 180-4 examples" =
  [%test_result: string list]
    (List.map
       [ "abc"; "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"; "" ]
       ~f:csp_source)
    ~expect:
      [ "'sha256-ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0='"
      ; "'sha256-JI1qYdIGOLjlwCaTDD5gOaM85Flk/yFn9uzt1BnbBsE='"
      ; "'sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU='"
      ]
;;

(* The bodies of every [<tag>...</tag>] (an element without attributes, i.e. inline)
   outside HTML comments. *)
let inline_blocks html ~tag =
  let without_comments =
    String.concat
      (List.mapi
         (String.Search_pattern.split_on (String.Search_pattern.create "<!--") html)
         ~f:(fun i part ->
           if i = 0
           then part
           else (
             match String.substr_index part ~pattern:"-->" with
             | Some j -> String.drop_prefix part (j + 3)
             | None -> "")))
  in
  let opening = sprintf "<%s>" tag
  and closing = sprintf "</%s>" tag in
  List.filter_map
    (List.drop
       (String.Search_pattern.split_on
          (String.Search_pattern.create opening)
          without_comments)
       1)
    ~f:(fun part ->
      Option.map (String.substr_index part ~pattern:closing) ~f:(fun j ->
        String.prefix part j))
;;

let directive policy name =
  String.split policy ~on:';'
  |> List.map ~f:String.strip
  |> List.find_map ~f:(fun d ->
    match String.lsplit2 d ~on:' ' with
    | Some (n, sources) when String.equal n name ->
      Some (String.split sources ~on:' ' |> List.filter ~f:(Fn.non String.is_empty))
    | _ -> None)
  |> Option.value ~default:[]
;;

let%test_unit "web/index.html's CSP allows each of its inline blocks by hash" =
  let html = In_channel.read_all "../web/index.html" in
  let policy =
    let marker = "http-equiv=\"Content-Security-Policy\" content=\"" in
    match String.substr_index html ~pattern:marker with
    | None -> failwith "web/index.html has no Content-Security-Policy meta"
    | Some i ->
      let rest = String.drop_prefix html (i + String.length marker) in
      String.prefix rest (String.index_exn rest '"')
  in
  let check ~tag ~directive:name =
    let blocks = inline_blocks html ~tag in
    if List.is_empty blocks then failwithf "web/index.html has no inline <%s>" tag ();
    List.iter blocks ~f:(fun body ->
      let source = csp_source body in
      if not (List.mem (directive policy name) source ~equal:String.equal)
      then
        failwithf
          "the CSP's %s does not allow the inline <%s> of web/index.html: it is now %s"
          name
          tag
          source
          ())
  in
  check ~tag:"style" ~directive:"style-src";
  check ~tag:"script" ~directive:"script-src"
;;
