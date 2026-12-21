# Build the packages of a dune lock directory as Nix derivations, one per package.
#
# `dune pkg lock` writes `lock.dune` plus one `<name>.<version>.pkg` file per resolved
# package (and a `<name>.<version>.files/` directory for the patches it carries). This
# module reads that directory in pure Nix — no import-from-derivation — and turns every
# package into an stdenv derivation that installs into its own prefix, with its
# dependencies wired in through OCAMLPATH, PATH and CAML_LD_LIBRARY_PATH (see
# setup-hook.sh). The compiler is one of these packages like any other. The project's own
# packages are built against them by `buildDuneProject` (project.nix).
#
# Everything dune emits that this module does not understand is an evaluation error,
# never a silent skip: unknown stanzas, actions, variables, source kinds, a `(choice …)`
# with no alternative for the requested platform, a comparison whose operands are only
# known at build time, a `depexts` entry with no nixpkgs attribute of that name.
#
# See docs/dune-lock-nix.md for how the pieces fit and what is not covered.
{
  pkgs,
  lib,
  system,
  # The lock directory, as a path (not a string): per-package `.files` directories are
  # interpolated individually, so that editing one package's patch rebuilds that package
  # and its dependents and not the whole closure.
  lockDir,
  # The dune-project whose `(package …)` stanzas name the project's packages and, in their
  # `(depends …)`, its direct dependencies.
  duneProject,
  # The opam repositories the lock was solved against, in the same order as
  # `(repositories (used …))` in lock.dune: `{ name; src; }` with `src` a flake input.
  # Their revs are checked against the lock, and they supply the `x-subpath` field dune
  # does not carry into the lock (OxCaml ships js_of_ocaml inside the compiler monorepo).
  opamRepos,
  # Per-package `drv: drv` overrides applied last (sandbox fixes for the compiler).
  overrides ? { },
}:
let
  inherit (builtins)
    readDir
    readFile
    pathExists
    attrNames
    isList
    isString
    head
    tail
    elemAt
    length
    match
    split
    throw
    ;
  sexp = import ./sexp.nix { inherit lib; };
  inherit (sexp) field;

  # ---------------------------------------------------------------------------
  # Platform

  platform =
    {
      x86_64-linux = {
        arch = "x86_64";
        os = "linux";
      };
      aarch64-linux = {
        arch = "arm64";
        os = "linux";
      };
      x86_64-darwin = {
        arch = "x86_64";
        os = "macos";
      };
      aarch64-darwin = {
        arch = "arm64";
        os = "macos";
      };
    }
    .${system} or (throw "dune-lock: no dune platform known for Nix system ${system}");

  # What opam reports on NixOS, and what the `depexts` tables key on.
  osVars = {
    os = platform.os;
    arch = platform.arch;
    os_family = "nixos";
    os_distribution = "nixos";
  };

  # A `((arch x86_64) (os linux))` platform description, as an attrset.
  platformOf = spec: lib.listToAttrs (map (kv: lib.nameValuePair (head kv) (elemAt kv 1)) spec);
  platformMatches = spec: platformOf spec == platform;

  # The value of a platform-dependent field: `(all_platforms X)` or
  # `(choice (PLATFORMS X) (PLATFORMS Y) …)`.
  selectPlatform =
    what: field:
    if field == null then
      null
    else if length field != 1 || !isList (head field) then
      throw "dune-lock: ${what}: expected one (all_platforms …) or (choice …) form"
    else
      let
        v = head field;
      in
      if head v == "all_platforms" then
        elemAt v 1
      else if head v == "choice" then
        let
          hits = builtins.filter (alt: lib.any platformMatches (head alt)) (tail v);
        in
        if hits == [ ] then
          throw "dune-lock: ${what}: no (choice …) alternative for ${platform.arch}/${platform.os}"
        else
          elemAt (head hits) 1
      else
        throw "dune-lock: ${what}: expected all_platforms or choice, got ${toString (head v)}";

  # ---------------------------------------------------------------------------
  # lock.dune

  lockDune = sexp.parse (readFile (lockDir + "/lock.dune"));
  lockLang = field "lang" lockDune;
  compilerPackage = head (field "ocaml" lockDune);
  solvedPlatforms = field "solved_for_platforms" lockDune;
  usedRepos = map (r: head (field "source" r)) (field "used" (field "repositories" lockDune));

  checkLock =
    if
      lockLang != [
        "package"
        "0.1"
      ]
    then
      throw "dune-lock: lock.dune is (lang package ${toString lockLang}); this module knows 0.1"
    else if !(lib.any platformMatches solvedPlatforms) then
      throw "dune-lock: the lock was not solved for ${platform.arch}/${platform.os}"
    else if length usedRepos != length opamRepos then
      throw "dune-lock: lock.dune used ${toString (length usedRepos)} repositories, flake.nix passes ${toString (length opamRepos)}"
    else
      lib.all (x: x) (
        lib.zipListsWith (
          used: repo:
          let
            rev = elemAt (match ".*#([0-9a-f]+)" used) 0;
          in
          if rev != repo.src.rev then
            throw "dune-lock: lock.dune was solved against ${used}, but the ${repo.name} flake input is at ${repo.src.rev}: re-run `dune pkg lock --workspace dune-workspace.pkg dune-pkg.lock` with the revs from flake.lock, or update flake.lock"
          else
            true
        ) usedRepos opamRepos
      );

  # ---------------------------------------------------------------------------
  # The .pkg files

  pkgFileNames = builtins.filter (n: lib.hasSuffix ".pkg" n) (attrNames (readDir lockDir));
  knownStanzas = [
    "version"
    "build"
    "install"
    "depends"
    "source"
    "extra_sources"
    "exported_env"
    "depexts"
  ];
  infos = map (
    file:
    let
      forms = sexp.parse (readFile (lockDir + "/${file}"));
      version = head (field "version" forms);
      base = lib.removeSuffix ".pkg" file;
      name = lib.removeSuffix ".${version}" base;
      unknown = builtins.filter (s: !(lib.elem s knownStanzas)) (map head forms);
      filesDir = lockDir + "/${base}.files";
      # `~` (opam's pre-release marker, as in v0.18~preview.133.03+642) is not allowed
      # in a store path name: the derivation and the patches directory get `-` for it.
      storeVersion = lib.replaceStrings [ "~" ] [ "-" ] version;
    in
    if name == base then
      throw "dune-lock: ${file}: file name does not end in its (version ${version})"
    else if unknown != [ ] then
      throw "dune-lock: ${file}: unknown stanza(s) ${toString unknown}"
    else
      {
        inherit
          name
          version
          storeVersion
          forms
          ;
        filesDir =
          if pathExists filesDir then
            builtins.path {
              path = filesDir;
              name = "${name}.${storeVersion}.files";
            }
          else
            null;
      }
  ) pkgFileNames;
  infoByName = lib.listToAttrs (map (i: lib.nameValuePair i.name i) infos);

  # "name=version …", for dl_substitute's view of what is installed.
  lockedVersions = lib.concatMapStringsSep " " (i: "${i.name}=${i.version}") infos;

  # ---------------------------------------------------------------------------
  # Version ordering (opam's: Debian-style, `~` sorts before the end of a segment)

  charOrder =
    c:
    if c == "~" then
      -1
    else if match "[A-Za-z]" c != null then
      lib.strings.charToInt c
    else
      lib.strings.charToInt c + 256;
  cmpInts =
    a: b:
    if a < b then
      -1
    else if a > b then
      1
    else
      0;
  cmpNonDigit =
    a: b:
    let
      as = lib.stringToCharacters a;
      bs = lib.stringToCharacters b;
      go =
        i:
        if i >= length as && i >= length bs then
          0
        else
          let
            ca = if i < length as then charOrder (elemAt as i) else 0;
            cb = if i < length bs then charOrder (elemAt bs i) else 0;
          in
          if ca != cb then cmpInts ca cb else go (i + 1);
    in
    go 0;
  versionParts = s: map (p: if isString p then p else lib.toIntBase10 (head p)) (split "([0-9]+)" s);
  versionCompare =
    a: b:
    let
      pa = versionParts a;
      pb = versionParts b;
      go =
        i:
        if i >= length pa && i >= length pb then
          0
        else
          let
            # Parts alternate non-digit (even index) and digit (odd index) in both.
            xa = if i < length pa then elemAt pa i else (if lib.mod i 2 == 0 then "" else 0);
            xb = if i < length pb then elemAt pb i else (if lib.mod i 2 == 0 then "" else 0);
            c = if isString xa then cmpNonDigit xa xb else cmpInts xa xb;
          in
          if c != 0 then c else go (i + 1);
    in
    go 0;

  # ---------------------------------------------------------------------------
  # Variables
  #
  # A resolved value is one of
  #   { static = "…"; }     known at evaluation time
  #   { bash = "…"; }       a bash expression valid inside double quotes, known only
  #                         when the package builds (`$out`, a `.config` variable)
  #   { undefined = true; } opam's "undefined variable"
  # `ctx` is { name; version; deps; } for the package being generated, where deps maps
  # the names of its dependencies (and of every locked package) to derivations.

  static = s: { static = s; };
  bash = s: { bash = s; };
  undefined = {
    undefined = true;
  };

  # The directories of an installed package, spread over its outputs the way nixpkgs
  # lays OCaml packages out (`buildDunePackage`: `out`, `dev`, `man`, `doc`): libraries
  # (lib/, with stublibs and the toplevel) in `dev`, binaries, etc and share in `out`,
  # man pages in `man`, documentation in `doc`. `outs` gives the four roots as bash
  # expressions: `$out`, `${!outputDev}`, … for the package being built (stdenv's
  # multiple-outputs hook sets `outputDev` to `dev`, or to `out` for a package in
  # `singleOutput`), or store paths for a dependency.
  #
  # As in opam, the global variables (`%{lib}`) name the directories themselves, while
  # the package-scoped ones (`%{pkg:X:lib}`, `%{pkg-self:share}`) add the package's own
  # subdirectory for lib, share, doc and etc (`pkg` is its name, or null for global).
  selfOuts = {
    out = "$out";
    dev = "\${!outputDev}";
    man = "\${!outputMan}";
    doc = "\${!outputDoc}";
  };
  depOuts = d: {
    out = "${d}";
    dev = "${lib.getDev d}";
    man = "${lib.getOutput "man" d}";
    doc = "${lib.getOutput "doc" d}";
  };
  prefixVar = outs: var: prefixVarOf null outs var;
  prefixVarOf =
    pkg: outs: var:
    let
      sub = root: d: if pkg == null then "${root}/${d}" else "${root}/${d}/${pkg}";
    in
    {
      prefix = outs.out;
      lib = sub outs.dev "lib";
      bin = "${outs.out}/bin";
      sbin = "${outs.out}/sbin";
      share = sub outs.out "share";
      doc = if pkg == null then "${outs.doc}/share/doc" else "${outs.doc}/share/doc/${pkg}";
      etc = sub outs.out "etc";
      man = "${outs.man}/share/man";
      toplevel = "${outs.dev}/lib/toplevel";
      stublibs = "${outs.dev}/lib/stublibs";
    }
    .${var} or null;

  resolveVar =
    ctx: name:
    let
      parts = lib.splitString ":" name;
      n = length parts;
      selfVar =
        var:
        if var == "name" then
          static ctx.name
        else if var == "version" then
          static ctx.version
        else if var == "dev" || var == "pinned" then
          static "false"
        else if var == "installed" then
          static "true"
        else if var == "enable" then
          static "enable"
        else if var == "build" then
          bash "$dl_build"
        else if prefixVarOf ctx.name selfOuts var != null then
          bash (prefixVarOf ctx.name selfOuts var)
        else
          # The package's own `.config` variable (exported_env's `%{_:stubsdir}%`).
          bash ''$(dl_var "${selfOuts.dev}" ${ctx.name} ${var})'';
      pkgVar =
        p: var:
        if p == ctx.name then
          selfVar var
        else if ctx.deps ? ${p} then
          let
            d = ctx.deps.${p};
          in
          if var == "name" then
            static p
          else if var == "version" then
            static d.duneLock.version
          else if var == "installed" then
            static "true"
          else if var == "enable" then
            static "enable"
          else if var == "dev" || var == "pinned" then
            static "false"
          else if prefixVarOf p (depOuts d) var != null then
            static (prefixVarOf p (depOuts d) var)
          else
            bash ''$(dl_var "${lib.getDev d}" ${p} ${var})''
        else if var == "installed" then
          static "false"
        else if var == "enable" then
          static "disable"
        else
          undefined;
    in
    if n == 1 then
      (
        if name == "jobs" then
          bash "$NIX_BUILD_CORES"
        else if name == "make" then
          static "make"
        else if name == "build" then
          bash "$dl_build"
        else if osVars ? ${name} then
          static osVars.${name}
        else if name == "os_version" then
          undefined
        else if name == "dev" || name == "with-test" || name == "with-doc" || name == "with-dev-setup" then
          static "false"
        else if prefixVar selfOuts name != null then
          bash (prefixVar selfOuts name)
        else
          throw "dune-lock: ${ctx.name}: unknown variable %{${name}}"
      )
    else if n == 2 && (head parts == "pkg-self" || head parts == "_") then
      selfVar (elemAt parts 1)
    else if n == 3 && head parts == "pkg" then
      pkgVar (elemAt parts 1) (elemAt parts 2)
    else
      throw "dune-lock: ${ctx.name}: unknown variable form %{${name}}";

  # A string with `%{…}` variables (dune style, no trailing `%`), resolved.
  resolveTemplate =
    ctx: s:
    let
      parts = map (p: if isString p then static p else resolveVar ctx (head p)) (
        split "%[{]([^}]*)[}]" s
      );
    in
    joinParts parts;

  # Likewise for opam-style `%{…}%` (exported_env values are written that way).
  resolveOpamTemplate =
    ctx: s:
    let
      parts = map (p: if isString p then static p else resolveVar ctx (head p)) (
        split "%[{]([^}]*)[}]%" s
      );
    in
    joinParts parts;

  joinParts =
    parts:
    if lib.any (p: p ? undefined) parts then
      undefined
    else if lib.all (p: p ? static) parts then
      static (lib.concatMapStrings (p: p.static) parts)
    else
      bash (
        lib.concatMapStrings (p: if p ? static then escapeForDoubleQuotes p.static else p.bash) parts
      );

  escapeForDoubleQuotes = lib.replaceStrings [ "\\" "\"" "$" "`" ] [ "\\\\" "\\\"" "\\$" "\\`" ];

  # A resolved value as one shell word.
  toWord =
    ctx: what: v:
    if v ? static then
      lib.escapeShellArg v.static
    else if v ? bash then
      "\"${v.bash}\""
    else
      throw "dune-lock: ${ctx.name}: ${what} uses an undefined variable";

  templateWord = ctx: s: toWord ctx "`${s}`" (resolveTemplate ctx s);

  # ---------------------------------------------------------------------------
  # Conditions: the filters of `(when …)` and `depexts`. Same three outcomes as a
  # variable, with `bash` a command (an exit status).

  isVarOnly = s: match "%[{][^}]*[}]" s != null;

  evalCond =
    ctx: e:
    if isString e then
      (
        if !isVarOnly e then
          throw "dune-lock: ${ctx.name}: a bare string `${e}` is not a condition"
        else
          let
            v = resolveVar ctx (lib.removeSuffix "}" (lib.removePrefix "%{" e));
          in
          if v ? undefined then
            undefined
          else if v ? static then
            (
              if v.static == "true" then
                static true
              else if v.static == "false" then
                static false
              else
                throw "dune-lock: ${ctx.name}: ${e} is `${v.static}`, not a boolean"
            )
          else
            bash ''[ "${v.bash}" = true ]''
      )
    else
      let
        op = head e;
        args = tail e;
        unary =
          if length args == 1 then
            head args
          else
            throw "dune-lock: ${ctx.name}: (${op} …) takes one argument";
        binary =
          f:
          if length args != 2 then
            throw "dune-lock: ${ctx.name}: (${op} …) takes two arguments"
          else
            f (resolveTemplate ctx (head args)) (resolveTemplate ctx (elemAt args 1));
        junction =
          isAnd:
          let
            rs = map (evalCond ctx) args;
            absorbing = if isAnd then false else true;
            # A static operand equal to the absorbing element decides the whole thing.
            decided = lib.any (r: r ? static && r.static == absorbing) rs;
            rest = builtins.filter (r: !(r ? static)) rs;
          in
          if decided then
            static absorbing
          else if lib.any (r: r ? undefined) rest then
            undefined
          else if rest == [ ] then
            static (!absorbing)
          else
            bash ("( " + lib.concatMapStringsSep (if isAnd then " && " else " || ") (r: r.bash) rest + " )");
      in
      if op == "not" then
        let
          r = evalCond ctx unary;
        in
        if r ? static then
          static (!r.static)
        else if r ? bash then
          bash "! ${r.bash}"
        else
          undefined
      else if op == "and" || op == "and_absorb_undefined_var" then
        junction true
      else if op == "or" || op == "or_absorb_undefined_var" then
        junction false
      else if op == "catch_undefined_var" then
        (
          if length args != 2 then
            throw "dune-lock: ${ctx.name}: (catch_undefined_var …) takes two arguments"
          else
            let
              r = evalCond ctx (head args);
            in
            if r ? undefined then evalCond ctx (elemAt args 1) else r
        )
      else if op == "=" || op == "<>" then
        binary (
          a: b:
          let
            eq = op == "=";
          in
          if a ? undefined || b ? undefined then
            undefined
          else if a ? static && b ? static then
            static ((a.static == b.static) == eq)
          else
            bash "[ ${toWord ctx op a} ${if eq then "=" else "!="} ${toWord ctx op b} ]"
        )
      else if
        lib.elem op [
          "<"
          "<="
          ">"
          ">="
        ]
      then
        binary (
          a: b:
          if a ? undefined || b ? undefined then
            undefined
          else if a ? static && b ? static then
            let
              c = versionCompare a.static b.static;
            in
            static (
              {
                "<" = c < 0;
                "<=" = c <= 0;
                ">" = c > 0;
                ">=" = c >= 0;
              }
              .${op}
            )
          else
            throw "dune-lock: ${ctx.name}: (${op} …) compares a value only known at build time; not supported"
        )
      else
        throw "dune-lock: ${ctx.name}: unknown condition (${op} …)";

  # ---------------------------------------------------------------------------
  # Actions → bash

  envUpdate =
    ctx: u:
    let
      op = head u;
      var = elemAt u 1;
      val = toWord ctx "withenv ${var}" (resolveTemplate ctx (elemAt u 2));
    in
    if op == "=" then
      "export ${var}=${val}"
    else if op == "+=" || op == ":=" then
      ''export ${var}=${val}"''${${var}:+:$${var}}"''
    else if op == "=+" || op == "=:" then
      ''export ${var}="''${${var}:+$${var}:}"${val}''
    else
      throw "dune-lock: ${ctx.name}: unknown environment update (${op} …)";

  # One argument of `(run …)`: a template, or `(when COND TEMPLATE)`.
  runArg =
    ctx: a:
    if isString a then
      "dl_args+=(${templateWord ctx a})\n"
    else if head a == "when" then
      let
        c = evalCond ctx (elemAt a 1);
        w = templateWord ctx (elemAt a 2);
      in
      if c ? undefined then
        throw "dune-lock: ${ctx.name}: (when …) argument with an undefined condition"
      else if c ? static then
        (if c.static then "dl_args+=(${w})\n" else "")
      else
        "if ${c.bash}; then dl_args+=(${w}); fi\n"
    else
      throw "dune-lock: ${ctx.name}: unexpected (${head a} …) as a run argument";

  actionToBash =
    ctx: a:
    if !isList a || a == [ ] then
      throw "dune-lock: ${ctx.name}: malformed action"
    else
      let
        op = head a;
        args = tail a;
      in
      if op == "run" then
        "dl_args=()\n" + lib.concatMapStrings (runArg ctx) args + ''"''${dl_args[@]}"'' + "\n"
      else if op == "progn" then
        lib.concatMapStrings (actionToBash ctx) args
      else if op == "patch" then
        (
          if ctx.filesDir == null then
            throw "dune-lock: ${ctx.name}: (patch ${head args}) but the lock has no .files directory for it"
          else
            "patch -p1 --no-backup-if-mismatch -i ${lib.escapeShellArg "${ctx.filesDir}/${head args}"}\npatchShebangs --build . > /dev/null\n"
        )
      else if op == "substitute" then
        "dl_substitute ${templateWord ctx (head args)} ${templateWord ctx (elemAt args 1)}\n"
      else if op == "withenv" then
        "(\n"
        + lib.concatMapStrings (u: envUpdate ctx u + "\n") (head args)
        + actionToBash ctx (elemAt args 1)
        + ")\n"
      else if op == "when" then
        let
          c = evalCond ctx (head args);
          body = actionToBash ctx (elemAt args 1);
        in
        if c ? undefined then
          throw "dune-lock: ${ctx.name}: (when …) action with an undefined condition"
        else if c ? static then
          (if c.static then body else "")
        else
          "if ${c.bash}; then\n${body}fi\n"
      else if op == "system" then
        "sh -c ${templateWord ctx (head args)}\n"
      else
        throw "dune-lock: ${ctx.name}: unsupported action (${op} …)";

  # ---------------------------------------------------------------------------
  # Sources

  fetchSpec =
    what: spec:
    if head spec != "fetch" then
      throw "dune-lock: ${what}: only (fetch …) sources are supported, got (${head spec} …)"
    else
      let
        body = tail spec;
        url = head (field "url" body);
        checksum = head (field "checksum" body);
        m = match "(sha256|sha512|md5)=(.*)" checksum;
        algo = elemAt m 0;
        hex = elemAt m 1;
      in
      if m == null || algo == "md5" then
        throw "dune-lock: ${what}: unsupported checksum ${checksum}"
      else
        pkgs.fetchurl ({ inherit url; } // { ${algo} = hex; });

  # `x-subpath` of the package's opam file in the first repository that has it.
  subpathOf =
    name: version:
    let
      hits = lib.concatMap (
        repo:
        let
          f = repo.src + "/packages/${name}/${name}.${version}/opam";
          m = if pathExists f then match ".*\nx-subpath: *\"([^\"]*)\".*" (readFile f) else null;
        in
        if m == null then [ ] else [ (head m) ]
      ) opamRepos;
    in
    if hits == [ ] then null else head hits;

  # ---------------------------------------------------------------------------
  # depexts: `(depexts (NAMES FILTER) …)`, read for os_distribution = nixos and mapped
  # onto nixpkgs attributes of the same name.

  depextsOf =
    ctx: forms:
    let
      entries = field "depexts" forms;
      selected = lib.concatMap (
        e:
        let
          c = evalCond ctx (elemAt e 1);
        in
        if c ? bash then
          throw "dune-lock: ${ctx.name}: a depexts filter needs build-time information"
        else if c ? static && c.static then
          head e
        else
          [ ]
      ) (if entries == null then [ ] else entries);
    in
    map (
      n: pkgs.${n} or (throw "dune-lock: ${ctx.name}: depext `${n}` is not a nixpkgs attribute")
    ) selected;

  # ---------------------------------------------------------------------------
  # Derivations

  # Packages kept in one output. Everything else gets out/dev/man/doc; a package whose
  # files would have to refer to each other across outputs in both directions (Nix
  # rejects such cycles), or whose build bakes a single prefix into what it installs,
  # goes here, with its reason.
  singleOutput = {
    # `./configure --prefix=%{prefix}` is compiled into ocamlc/ocamlopt and ocamlfind's
    # findlib.conf alike: the standard library (lib/ocaml) has to sit beside bin/.
    oxcaml-compiler = true;
    # Split, Nix finds a reference cycle between its outputs: the ocamlfind binary has
    # the path of findlib.conf (lib/) compiled in, and what findlib installs under lib/
    # (findlib.conf, topfind, its Makefile.config) names the install prefix with
    # bin/ocamlfind in it.
    ocamlfind = true;
    # The same cycle: the ocamlbuild binary has its library directory compiled in, and
    # the installed lib/ocamlbuild/ocamlbuild_config.ml and Makefile.config record the
    # bin directory.
    ocamlbuild = true;
  };

  mkPackage =
    info:
    let
      inherit (info) name version forms;
      ctx = {
        inherit name version;
        inherit (info) filesDir;
        deps = packages;
      };
      depNames = selectPlatform "${name}: depends" (field "depends" forms);
      depDrvs = map (
        d: packages.${d} or (throw "dune-lock: ${name} depends on ${d}, which is not in the lock")
      ) (if depNames == null then [ ] else depNames);
      depexts = depextsOf ctx forms;
      buildFields = selectPlatform "${name}: build" (field "build" forms);
      buildAction = if buildFields == null then null else head (field "action" buildFields);
      installAction = selectPlatform "${name}: install" (field "install" forms);
      source = field "source" forms;
      extraSources = field "extra_sources" forms;
      exportedEnv = field "exported_env" forms;
      subpath = subpathOf name version;
      envLines = lib.concatMapStrings (
        u:
        let
          v = resolveOpamTemplate ctx (elemAt u 2);
        in
        "dl_env_line ${lib.escapeShellArg (head u)} ${lib.escapeShellArg (elemAt u 1)} ${toWord ctx "exported_env" v}\n"
      ) (if exportedEnv == null then [ ] else exportedEnv);
    in
    pkgs.stdenv.mkDerivation ({
      pname = name;
      version = info.storeVersion;

      src = if source == null then null else fetchSpec "${name}: source" (head source);
      # Packages without a source (conf-*, the compiler's config shims) build in an
      # empty directory, as under dune.
      unpackPhase = lib.optionalString (source == null) ''
        runHook preUnpack
        mkdir source
        sourceRoot=source
        runHook postUnpack
      '';
      # dune drops `x-subpath` when locking; the opam file still has it.
      setSourceRoot = lib.optionalString (subpath != null) ''sourceRoot="$(echo */${subpath})"'';
      # Extra sources land, under their given names, at the root of the source tree.
      postUnpack = lib.concatMapStrings (
        es:
        let
          fname = head es;
          drv = fetchSpec "${name}: extra source ${fname}" (elemAt es 1);
        in
        ''
          cp -- ${drv} "$sourceRoot/${fname}"
          chmod u+w "$sourceRoot/${fname}"
        ''
      ) (if extraSources == null then [ ] else extraSources);

      outputs =
        if singleOutput ? ${name} then
          [ "out" ]
        else
          [
            "out"
            "dev"
            "man"
            "doc"
          ];

      nativeBuildInputs = [
        pkgs.opam-installer
      ]
      # dl_substitute runs perl; only the packages that use (substitute …) get it, so
      # it does not enter every derivation's hash.
      ++ lib.optional (lib.hasInfix "\"substitute\"" (builtins.toJSON forms)) pkgs.perl
      ++ depexts;
      # Dependencies propagate: as in an opam switch, a package sees the whole closure.
      # System packages travel with their conf-* package to the packages that build
      # against them (zarith needs gmp's headers, the compiler needs rsync).
      propagatedBuildInputs = depDrvs ++ depexts;
      propagatedNativeBuildInputs = depexts;
      setupHook = ./setup-hook.sh;

      dontConfigure = true;
      # OCaml object files are not for `strip`.
      dontStrip = true;

      DL_LOCKED_VERSIONS = lockedVersions;

      buildPhase = ''
        runHook preBuild
        source ${./lib.sh}
        export HOME="$TMPDIR"
        export DUNE_CACHE=disabled
        export OCAMLFIND_DESTDIR="''${!outputDev}/lib"
        export OCAMLFIND_LDCONF=ignore
        mkdir -p "''${!outputDev}/lib" "$out/bin"
        dl_build="$PWD"
        # Scripts in the sources (dune rule actions, configure helpers) start with
        # `#!/usr/bin/env …` or `#!/bin/bash`, neither of which exists in the sandbox.
        # Repeated after each lock patch, for scripts a patch adds.
        patchShebangs --build . > /dev/null
        ${if buildAction == null then "" else actionToBash ctx buildAction}
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall
        ${if installAction == null then "" else actionToBash ctx installAction}
        if [ -f ${lib.escapeShellArg name}.install ]; then
          dl_install_file ${lib.escapeShellArg name}.install
        fi
        if [ -f ${lib.escapeShellArg name}.config ]; then
          install -Dm644 ${lib.escapeShellArg name}.config "''${!outputDev}/nix-support/dune-lock/${name}.config"
        fi
        mkdir -p "''${!outputDev}/nix-support"
        ${envLines}
        # extjs/third-party-notices.sh recognises an OCaml package's doc output by this.
        mkdir -p "''${!outputDoc}/nix-support"
        echo ${lib.escapeShellArg name} > "''${!outputDoc}/nix-support/dune-lock-package"
        rmdir --ignore-fail-on-non-empty "$out/bin" "''${!outputDev}/lib"
        # Every output exists, even when nothing was installed into it.
        mkdir -p "$out" "''${!outputDev}" "''${!outputMan}" "''${!outputDoc}"
        runHook postInstall
      '';

      passthru = {
        duneLock = {
          inherit name version depNames;
        };
      };
    });

  # dune itself is never in a lock (the running dune is the build tool); build the
  # version the lock was solved with from the same release tarball as dune-configurator,
  # whose source the lock does record.
  duneConfigurator =
    infoByName.dune-configurator
      or (throw "dune-lock: the lock has no dune-configurator, which is where dune's own source is taken from");
  dune = pkgs.stdenv.mkDerivation {
    pname = "dune";
    version = duneConfigurator.storeVersion;
    src = fetchSpec "dune: source" (head (field "source" duneConfigurator.forms));
    outputs = [
      "out"
      "dev"
      "man"
      "doc"
    ];
    propagatedBuildInputs = [ packages.ocaml ];
    setupHook = ./setup-hook.sh;
    dontConfigure = true;
    dontStrip = true;
    buildPhase = ''
      runHook preBuild
      export HOME="$TMPDIR"
      ocaml boot/bootstrap.ml -j "$NIX_BUILD_CORES"
      ./_boot/dune.exe build dune.install --release --profile dune-bootstrap -j "$NIX_BUILD_CORES"
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      ./_boot/dune.exe install --prefix "$out" --libdir "$dev/lib" --mandir "$man/share/man" \
        --docdir "$doc/share/doc" dune
      mkdir -p "$doc/nix-support"
      echo dune > "$doc/nix-support/dune-lock-package"
      runHook postInstall
    '';
    passthru.duneLock = {
      name = "dune";
      inherit (duneConfigurator) version;
      depNames = [ "ocaml" ];
    };
  };

  packages =
    assert checkLock;
    lib.mapAttrs (
      name: info:
      let
        drv = mkPackage info;
      in
      if overrides ? ${name} then overrides.${name} drv else drv
    ) infoByName
    // {
      inherit dune;
    };

  # ---------------------------------------------------------------------------
  # The project's packages and direct dependencies, from dune-project.

  # Every `(package …)` stanza, as its body.
  projectPackageForms = map tail (
    builtins.filter (f: isList f && f != [ ] && head f == "package") (sexp.parse (readFile duneProject))
  );
  projectPackages = map (p: head (field "name" p)) projectPackageForms;

  # The union of the packages' `depends`, as `dune pkg lock` solves it, less the
  # project's own packages (a package may depend on another one of the project).
  projectDepends =
    let
      all = lib.concatMap (
        p:
        let
          deps = field "depends" p;
        in
        if deps == null then [ ] else map (d: if isString d then d else head d) deps
      ) projectPackageForms;
      external = builtins.filter (d: !(lib.elem d projectPackages)) (lib.unique all);
    in
    if projectPackageForms == [ ] then
      throw "dune-lock: ${toString duneProject} has no (package …) stanza"
    else if external == [ ] then
      throw "dune-lock: no (package …) in ${toString duneProject} has any (depends …)"
    else
      external;

  # What a build of the project needs on its PATH/OCAMLPATH: dune plus the direct
  # dependencies (their closures come along through propagation).
  projectDeps = [
    dune
  ]
  ++ map (
    n: packages.${n} or (throw "dune-lock: dune-project depends on ${n}, which is not in the lock")
  ) projectDepends;
in
{
  inherit
    packages
    dune
    platform
    compilerPackage
    projectPackages
    projectDepends
    projectDeps
    singleOutput
    ;

  # Build packages of the project with dune against these: `dune build -p`, `dune
  # runtest -p`, `dune install`, like nixpkgs' buildDunePackage. See project.nix.
  buildDuneProject = import ./project.nix {
    inherit lib projectPackages projectDeps;
    inherit (pkgs) stdenv;
  };

  # Every package the project build transitively depends on, by following the lock's
  # `depends`. The `doc` outputs are not propagated (only `out` is, as in nixpkgs), so
  # whoever wants the closure's licence files has to walk this.
  projectClosure =
    let
      walk =
        seen: todo:
        if todo == [ ] then
          seen
        else
          let
            n = head todo;
            rest = tail todo;
          in
          if lib.elem n seen then
            walk seen rest
          else
            walk (seen ++ [ n ]) (
              rest
              ++ (
                let
                  dn = packages.${n}.duneLock.depNames or null;
                in
                if dn == null then [ ] else dn
              )
            );
    in
    map (n: packages.${n}) (walk [ ] ([ "dune" ] ++ projectDepends));

  # Every output of every locked package in one buildable tree (nix build …#deps):
  # <name>/<output>.
  all = pkgs.linkFarm "dune-lock-deps" (
    lib.concatLists (
      lib.mapAttrsToList (
        name: d:
        map (o: {
          name = "${name}/${o}";
          path = d.${o};
        }) (d.outputs or [ "out" ])
      ) packages
    )
  );
}
