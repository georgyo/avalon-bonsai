# A parser for the S-expressions dune writes (lock files, dune-project), in pure Nix.
#
# `parse text` returns a list of top-level forms. Atoms and quoted strings both become
# Nix strings (dune treats them alike everywhere these files use them; a quoted string
# has its escapes decoded), lists become Nix lists. Comments (`; …`) are dropped.
#
# The whole text is tokenized with one `builtins.split` over a regular expression, so
# parsing a lock file costs a handful of regex matches rather than a Nix recursion per
# character; the tree is then folded over the token list with an explicit stack.
{ lib }:
let
  inherit (builtins)
    split
    isList
    isString
    substring
    stringLength
    match
    head
    tail
    length
    elemAt
    foldl'
    throw
    ;

  # One token per alternative: `(`, `)`, a quoted string (with backslash escapes), a
  # comment, or a bare atom (anything up to whitespace, parentheses, quotes, `;`).
  # Nix's regexes are POSIX extended, hence the bracket-expression spelling.
  tokenRegex = "(\\(|\\)|\"([^\"\\\\]|\\\\.)*\"|;[^\n]*|[^][()\"[:space:];]+)";

  # Decode the escapes of a quoted string's contents: `\\`, `\"`, `\%` (dune's escape
  # for a literal `%`, so that `%{…}` is not a variable), `\n`, `\t`, `\r`, and a
  # backslash-newline continuation.
  unescape =
    s:
    lib.concatStrings (
      map (
        part:
        if isString part then
          part
        else
          let
            c = head part;
          in
          if c == "\\" then
            "\\"
          else if c == "\"" then
            "\""
          else if c == "%" then
            "%"
          else if c == "n" then
            "\n"
          else if c == "t" then
            "\t"
          else if c == "r" then
            "\r"
          else if c == "\n" then
            ""
          else
            throw "dune-lock sexp: unknown string escape \\${c}"
      ) (split "\\\\(.)" s)
    );

  # Fold one token into the parse state: `stack` is a list of the lists currently
  # open (innermost first), `top` the completed top-level forms.
  step =
    state: tok:
    if tok == "(" then
      state // { stack = [ [ ] ] ++ state.stack; }
    else if tok == ")" then
      if state.stack == [ ] then
        throw "dune-lock sexp: unbalanced ')'"
      else
        let
          closed = head state.stack;
          rest = tail state.stack;
        in
        if rest == [ ] then
          state
          // {
            stack = [ ];
            top = state.top ++ [ closed ];
          }
        else
          state // { stack = [ ((head rest) ++ [ closed ]) ] ++ (tail rest); }
    else if substring 0 1 tok == ";" then
      state
    else
      let
        atom = if substring 0 1 tok == "\"" then unescape (substring 1 (stringLength tok - 2) tok) else tok;
      in
      if state.stack == [ ] then
        state // { top = state.top ++ [ atom ]; }
      else
        state // { stack = [ ((head state.stack) ++ [ atom ]) ] ++ (tail state.stack); };

  parse =
    text:
    let
      pieces = split tokenRegex text;
      # `split` alternates unmatched text (must be whitespace) and match groups.
      tokens = lib.concatMap (
        p:
        if isString p then
          (
            if match "[[:space:]]*" p != null then
              [ ]
            else
              throw "dune-lock sexp: unexpected text ${lib.strings.escapeNixString p}"
          )
        else
          [ (head p) ]
      ) pieces;
      final = foldl' step {
        stack = [ ];
        top = [ ];
      } tokens;
    in
    if final.stack != [ ] then throw "dune-lock sexp: unbalanced '(' at end of input" else final.top;

  # Field access on a parsed stanza body: `field "version" [ ["version" "1"] … ]`
  # returns the list after the keyword, or null when the stanza has no such field.
  field =
    name: forms:
    let
      hits = builtins.filter (f: isList f && f != [ ] && head f == name) forms;
    in
    if hits == [ ] then
      null
    else if length hits > 1 then
      throw "dune-lock sexp: field ${name} given more than once"
    else
      tail (head hits);
in
{
  inherit
    parse
    field
    unescape
    ;
}
