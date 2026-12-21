# Building from the dune lock with Nix (`nix/dune-lock/`)

How the flake builds this project's toolchain hermetically. It takes the resolution
`dune pkg lock` produced (`dune-pkg.lock/`, see
[dune-package-management.md](dune-package-management.md)) and turns each locked package
into a Nix derivation of its own, in pure Nix, without import-from-derivation. The
compiler (`oxcaml-compiler` 5.4.0-ox9) is one of those derivations. The project's own
packages (the site, the scene harness and `helloworld`) are then built against them with
nixpkgs' `buildDunePackage`, fed the lock's compiler, ocamlfind and dune instead of
nixpkgs' OCaml (see [buildDunePackage](#the-projects-packages-builddunepackage) below).

```sh
nix build .#default                       # the client bundle (main.bc.js, index.html, notices)
nix build .#deps                          # every locked package, one tree of symlinks
nix build .#dune-lock-pkgs.zarith         # one package (legacyPackages)
nix build .#dune-lock-pkgs.oxcaml-compiler
nix build .#dune-lock-pkgs.dune           # the dune the packages are built with
nix develop                               # a shell on this toolchain
nix run .#update-dune-lock                # re-solve the lock (see below)
```

## How it works

`nix/dune-lock/default.nix` is a function of the lock directory, the dune-project, the
opam repository flake inputs and a platform; `flake.nix` calls it once per system.

1. **Parse.** `sexp.nix` tokenizes a file with one `builtins.split` and folds the tokens
   into nested Nix lists; atoms and quoted strings (escapes decoded) are strings. It reads
   `lock.dune`, every `<name>.<version>.pkg`, and `dune-project`.
2. **Check the lock.** `(lang package 0.1)`; the requested platform is among
   `solved_for_platforms`; the revs in `(repositories (used …))` equal the revs of the
   `oxcaml-opam` and `opam-repository` flake inputs, in order — otherwise evaluation stops
   with the `dune pkg lock` command to re-run (the opam files of those inputs are read,
   see below; `nix run .#update-dune-lock` keeps the revs in step).
3. **Select the platform.** Every `(build …)`, `(install …)`, `(depends …)` value is
   either `(all_platforms X)` or `(choice (PLATFORMS X) …)`; the alternative whose
   platform list contains `{arch, os}` of the Nix system wins, and none matching is an
   error. Supported systems: x86_64-linux (verified), aarch64-linux, x86_64-darwin and
   aarch64-darwin (declared in the lock; not tried).
4. **Resolve variables.** A `%{…}` in the lock is one of three things:
   - known at evaluation time: `%{make}`, `%{os}`/`%{os_family}`/`%{os_distribution}`
     (`linux`, `nixos`, `nixos`), `%{arch}`, `%{pkg-self:name|version|dev|pinned}`,
     `%{pkg:X:version|installed|enable|dev}`, and the install directories of a
     dependency (`%{pkg:X:lib}` is `<store path of X>/lib`);
   - known when the package builds: `%{build}` (the unpacked source), `%{jobs}`,
     `%{prefix}`/`%{lib}`/`%{bin}`/`%{man}`/… (the package's own outputs, see "Outputs"
     below), and any
     other `%{pkg:X:var}` — a `.config` variable in opam's terms (`ocaml:preinstalled`,
     `ocaml:native`, `oxcaml-compiler:release`). Those are read at build time from the
     `<X>.config` file X's build wrote, kept at `nix-support/dune-lock/<X>.config` in X's
     output (`dl_var` in `lib.sh`);
   - undefined: `%{os_version}`, and any variable of a package not in the lock (except
     `installed`, which is `false`).
5. **Evaluate conditions** (`(when …)` and `depexts` filters): `=`, `<>`, `<`, `<=`,
   `>`, `>=` (opam's version ordering, `~` before everything), `not`, `and`/`or` and
   their `_absorb_undefined_var` forms, `catch_undefined_var`. A condition that is fully
   known at evaluation time is folded away (`(>= %{pkg:ocaml:version} 4.02.0)` is just
   true); one that needs a `.config` variable becomes a bash `if`; an ordering
   comparison on a build-time value is rejected.
6. **Translate actions to bash**: `run` (argument lists, including `(when COND ARG)`
   arguments), `progn`, `patch` (`patch -p1` with the file from the package's `.files`
   directory), `substitute` (opam-style `%{…}%` in a `.in` file: `pkg:installed`,
   `pkg:version`, `pkg:installed?a:b`), `withenv`, `when`, `system`. Anything else
   fails evaluation.
7. **Make the derivation.** `src` is `fetchurl` of the `(source (fetch (url) (checksum)))`
   (sha256 or sha512); `(extra_sources …)` are fetched the same way and copied to the
   source root under their names; a package without a source builds in an empty
   directory. Dependencies are `propagatedBuildInputs`, so a package sees its whole
   closure (as in an opam switch); `setup-hook.sh`, installed by every package, puts each
   dependency's `lib/` on `OCAMLPATH`, `lib/stublibs` on `CAML_LD_LIBRARY_PATH` and
   sources its exported environment. The build phase runs the build action with
   `OCAMLFIND_DESTDIR=$out/lib` and `OCAMLFIND_LDCONF=ignore`; the install phase runs the
   install action if there is one, then processes `<name>.install` if the build left
   one (nixpkgs' `opam-installer`, `lib:` under `lib/<name>`, `doc:` under
   `share/doc/<name>`), keeps `<name>.config`, and writes the package's `(exported_env …)`
   to `nix-support/dune-lock-env.sh`.
8. **`depexts`.** The `(depexts (NAMES FILTER) …)` table is evaluated for
   `os_distribution = nixos` and every selected name must be a nixpkgs attribute (`gmp`,
   `pkg-config`, `autoconf`, `which`, `rsync`). They are propagated with the `conf-*`
   package, so `zarith` builds against gmp and the compiler's `make install` finds rsync.
9. **`dune` itself** is never in a lock — the running dune is the build tool. It is built
   from the release tarball the lock records for `dune-configurator` (same version,
   3.25.0): `ocaml boot/bootstrap.ml`, then `dune build dune.install --release --profile
   dune-bootstrap`, then `dune install`.

The project's direct dependencies are the names in `dune-project`'s `(package … (depends
…))` stanzas (their union, which is what `dune pkg lock` solves; only `avalon-bonsai`
declares any); `dune` plus those (and their closures, through propagation) are the
`buildInputs` of the three project derivations in `flake.nix` and of the dev shell.

## Things the lock does not say

- **`x-subpath`.** OxCaml 5.4 ships js_of_ocaml (and merlin) inside the compiler
  monorepo; their opam files point at a subdirectory with `x-subpath: "external/js_of_ocaml"`.
  `dune pkg lock` does not carry that field into the lock (dune builds the package at the
  archive root and fails on the monorepo's top-level dune files). The module reads the
  field from the pinned opam repository inputs instead (`<repo>/packages/<name>/<name>.<version>/opam`)
  and sets the source root accordingly. This is why the repository revs are checked.
- **Sandbox fixes.** Every build runs `patchShebangs` on its source tree, and again
  after each lock patch: dune rule actions and configure helpers start with
  `#!/usr/bin/env …` or `#!/bin/bash` (core_unix, incremental), which the sandbox lacks.
  A lock patch whose context includes a script's first line would no longer apply; none
  in this lock does.
- **Per-package overrides** (`nix/dune-lock/overrides.nix`, two entries):
  - `oxcaml-compiler`: its Makefiles hardcode `SHELL = /usr/bin/env bash`.
  - `ocamlfind`: findlib installs `topfind` into the compiler's standard library
    directory unless OCaml is "preinstalled" (the lock's `-no-topfind` condition), and
    the compiler is a read-only store path here. It goes to ocamlfind's own
    `lib/toplevel` instead, which is exported on `OCAMLTOP_INCLUDE_PATH` so that `#use
    "topfind"` (topkg's `ocaml pkg/pkg.ml`) finds it.
- **Package-scoped directories.** As in opam, `%{pkg:X:lib}`, `%{pkg:X:share}`,
  `%{pkg:X:etc}` include the package's own subdirectory (`<prefix>/share/X`; `doc` is
  `<prefix>/share/doc/X`), while the global `%{lib}`, `%{share}` are the prefix's.
- **`(substitute …)`** also turns `%%` into `%`, opam's escape.
- **`exported_env`'s `=`** is applied as a prepend (like `+=`) rather than an assignment:
  a dependent's environment is assembled from many packages' files in no fixed order,
  and `ocaml`'s `(= CAML_LD_LIBRARY_PATH …)` would otherwise drop what earlier packages
  added. Only search-path variables are set this way in the lock.
- **Store names.** `~` is not allowed in a store path name, so the derivation of
  `base.v0.18~preview.133.03+642` is `base-v0.18-preview.133.03+642`; the real version
  is `passthru.duneLock.version` and is what `%{pkg:base:version}` expands to.

## Outputs

Like nixpkgs' `buildDunePackage`, every package has the outputs `out`, `dev`, `man` and
`doc`, all created even when empty:

| Output | Holds | Variables |
| --- | --- | --- |
| `dev` | libraries (`lib/`, incl. `lib/stublibs`, `lib/toplevel`), `nix-support/` (propagated inputs, setup hook, `dune-lock/<X>.config`, `dune-lock-env.sh`) | `%{lib}`, `%{stublibs}`, `%{toplevel}` |
| `out` | programs and data (`bin/`, `sbin/`, `etc/`, `share/`) | `%{bin}`, `%{sbin}`, `%{etc}`, `%{share}`, `%{prefix}` |
| `man` | `share/man` | `%{man}` |
| `doc` | `share/doc`, plus the `nix-support/dune-lock-package` marker the licence-notice script uses | `%{doc}` |

`.install` files go through `opam-installer` with `--libdir`/`--stubsdir`/`--topdir` on
`dev`, `--mandir` on `man` and `--docdir` on `doc`. A dependency's `%{pkg:X:lib}` is X's
`dev`, `%{pkg:X:bin}` X's `out`, and so on. `doc` and `man` are not propagated, so
`flake.nix` takes every output of the closure (`projectClosure`) when it collects licence
texts.

Three packages stay single-output (`singleOutput` in `default.nix`):

- **`oxcaml-compiler`**: `./configure --prefix` is compiled into ocamlc/ocamlopt, so the
  standard library (`lib/ocaml`) has to sit beside `bin/`.
- **`ocamlfind`**: split, its outputs reference each other and Nix rejects the cycle. The
  binary has the path of `findlib.conf` (lib) compiled in, and `findlib.conf`, `topfind`
  and its `Makefile.config` (lib) name `bin/ocamlfind`.
- **`ocamlbuild`**: the same cycle. The binary embeds its library directory, and
  `ocamlbuild_config.ml`/`Makefile.config` record the bin directory.

What the split saves is limited by the compiler. A tool's `out` no longer pulls in its
own libraries, but anything built with the compiler references it: `bin/js_of_ocaml`
has the compiler's `lib/ocaml` path compiled in (`nix why-depends --precise`). Measured
on x86_64-linux:

| Path | Self | Closure |
| --- | --- | --- |
| `oxcaml-compiler` (single) | 3,974 MiB | 4,434 MiB |
| `js_of_ocaml-compiler.out` | 88 MiB | 4,529 MiB |
| `js_of_ocaml-compiler.dev` | 140 MiB | 4,985 MiB |
| `core.out` / `core.dev` | 0 / 804 MiB | 0 / 7,834 MiB |
| `dune.out` | 33 MiB | 4,466 MiB |
| `.#deps` (every output) | | 10.7 GiB (unchanged) |

## The project's packages: buildDunePackage

`flake.nix` builds `avalon-bonsai` (`packages.default`), `harness` and `helloworld` with
nixpkgs' own `buildDunePackage` (`pkgs/build-support/ocaml/dune.nix`), unpatched.
`nix/dune-lock/build-dune-package.nix` makes the lock's toolchain its toolchain:

```nix
pkgs.ocamlPackages.buildDunePackage.override {
  ocaml = packages.ocaml-variants;   # + meta.platforms, see below
  findlib = packages.ocamlfind;
  dune_3 = duneLock.dune;
  dune_2 = throw "…";
}
```

wrapped with `lib.extendMkDerivation` to add the two shims that are not toolchain
arguments (the setup-hook adapter and the postHook below). `dune.nix` takes only `lib`,
`stdenv`, `ocaml`, `findlib`, `dune_2` and `dune_3`, so overriding that one function is
enough; no `ocaml-ng.mkOcamlPackages` set or `overrideScope` is needed, and nothing else
of nixpkgs' OCaml is evaluated. Each derivation then gets buildDunePackage's defaults:
`dune build -p <pname>` (the release profile), `dune runtest -p <pname>`, `dune install
<pname>` into the outputs `out`/`dev`/`man`/`doc`, and `strictDeps`. Its `buildInputs` are
`duneLock.projectDeps`, as before.

### Shims

| What | Why |
| --- | --- |
| `ocaml` is the lock's `ocaml-variants` (`(ocaml ocaml-variants)` in `lock.dune`), with `meta.platforms` set to the four platforms the lock is solved for | buildDunePackage uses `ocaml.version` and `ocaml.meta.platforms` (its default for the package's `meta.platforms`). The lock's derivations have no `meta.platforms`, so evaluation fails without it. `meta` does not enter the derivation, so this is the lock's store path unchanged. `ocaml-variants` has no files of its own; it propagates `oxcaml-compiler`, which puts `ocamlc`/`ocamlopt` on PATH from `nativeBuildInputs`. |
| `findlib` is the lock's `ocamlfind` | Its setup hook is the lock's `setup-hook.sh`. nixpkgs' findlib hook (`addOCamlPath` over `lib/ocaml/<version>/site-lib`, `OCAMLFIND_DESTDIR=$out/…`, `createFindlibDestdir`, `detectOcamlConflicts`) is never in the build, so there is no conflict between the two to resolve. |
| `dune_3` is the lock's dune (3.25.0); `dune_2` throws | `duneVersion` defaults to `"3"`. `Dune.version` drives `dune install`'s flags (`--docdir`/`--mandir`/`--etcdir` from 2.9, `--bindir`/`--datadir` from 3.0), and 3.25.0 gets them all. |
| `host-env-hook.sh` in `nativeBuildInputs`: `addEnvHooks "$targetOffset" dlAddPackageToEnv` when `strictDeps` is set | `setup-hook.sh` registers its env hook only once (each of the ~200 packages would otherwise add every input N times), at the host offset of the first dune-lock package stdenv sources. Under `strictDeps` stdenv sources the build-time inputs first (the compiler, dune, ocamlfind: offset -1), so the hook would only see `nativeBuildInputs`, and no library in `buildInputs` would reach `OCAMLPATH`. The adapter registers it for the host-side inputs too, which is what nixpkgs' findlib hook does from `nativeBuildInputs`. Without `strictDeps` (the dev shell via `inputsFrom`) every env hook already runs on every input, so it does nothing. |
| `postHook`: `OCAMLFIND_DESTDIR=${!outputDev}/lib` | buildDunePackage sets `<dev>/lib/ocaml/<ocaml.version>/site-lib/` (i.e. `…/5.4.0+ox/site-lib`), where nixpkgs' findlib hook would look. The lock's packages and its setup hook use `<dev>/lib`, so a library built this way is found the same way as a locked one. It runs after buildDunePackage's own postHook. (Ours install no library: only dune's `META`/`dune-package` go there.) |
| `postHook`: `DUNE_CACHE=disabled` | As in the lock's builds. Without it every dune command prints that it cannot create `/homeless-shelter/.cache/dune` and disables the cache. That is harmless, but it is noise. `HOME` needs no shim. |

What needed nothing: `ocaml.version` being `5.4.0+ox` (`lib.versionOlder` splits it into
`5 4 0 +ox`: `minimalOCamlVersion = "5.4"` passes and `"5.5"` throws, as it should; the
derivation names become `ocaml5.4.0+ox-<pname>-0.1.0`, a valid store name). No lock
package changes: `.#deps` has the same derivation as before.

### Per-package parts (flake.nix)

- **All three**: `buildInputs = duneLock.projectDeps`.
- **Site and harness**: `nativeBuildInputs = [ js_of_ocaml-compiler ]`. Under `strictDeps`
  only `nativeBuildInputs` are on PATH, and dune runs the `js_of_ocaml` binary. Their
  install stanzas put the files under `share/<package>/` (`dune install` has no section
  for the prefix root), so `postInstall` moves that directory's contents to the root of
  `$out` (`flattenShare`), which keeps the deployed layout.
- **Site**: `postBuild` greps for the effect-handler stub; `checkPhase` is replaced by
  `dune runtest test` (see below); `postCheck` is the dev-profile `dune build @check`;
  `preInstall` is the release-size guard; `postInstall` writes `THIRD_PARTY_NOTICES.txt`
  (after the flattening, since it prepends a line to `$out/main.bc.js`); `installCheckPhase`
  runs `node --check` and `tests/smoke/bundle.cjs`. All as before, as hooks.
- **helloworld**: `postCheck` runs the executable (`dune runtest -p helloworld` runs
  nothing; there are no tests); `meta.mainProgram = "helloworld.exe"`.

### dune-project and the dune files

`dune-project` declares `avalon-bonsai` (with the `depends` the lock is solved from,
unchanged), `avalon-bonsai-harness` and `helloworld` (no `depends` of their own: same tree,
same lock; `nix run .#update-dune-lock` gives no diff, `dependency_hash` included).
`avalon-bonsai` no longer needs `(allow_empty)`. Install stanzas: `bin/dune` installs
`main.bc.js`, the new root `dune` installs all of `web/` (`(source_trees (web as .))`),
both in `share` of `avalon-bonsai`. `harness/dune` installs `main.bc.js` and `index.html`.
`helloworld/dune` has `(public_name helloworld.exe)`, which keeps the installed name
`bin/helloworld.exe`.

`nix/dune-lock/default.nix` changed in one place: `projectDepends` now takes the union of
every `(package … (depends …))` stanza (the sexp `field` helper rejects a repeated field,
so a second `package` stanza failed evaluation). This is evaluation-only; no package
derivation changes.

### What buildDunePackage's defaults do not cover

- **The unit tests are not run by `dune runtest -p avalon-bonsai`.** `-p` means the
  release profile, and there ppx_inline_test drops every test body: with a failing test
  in `test/`, `dune runtest -p avalon-bonsai` exits 0. (`--profile dev` after `-p` would
  run them.) Tagging the test library `(package avalon-bonsai)` would not help either: a
  private library attached to a package may only depend on libraries of that package, so
  `avalon_core` would have to be attached too, and `--only-packages` then hides it from
  `dune build -p avalon-bonsai-harness` ("Library "avalon_core" not found"). So the test
  library stays untagged and the site's `checkPhase` is `dune runtest test`, as before:
  dev profile, and a failing test fails `nix build .#default` (`FAILED 1 / 6 tests`).
- **The `avalon-bonsai.install` check** is now the build itself: `dune build -p
  avalon-bonsai` builds the `@install` alias, which is `avalon-bonsai.install`. It was a
  dev-profile build that guarded against the stanza losing `(allow_empty)`, which is gone.
  A dev-profile build of it in `checkPhase` would now link the dev bundle into
  `_build/default/bin/main.bc.js`, which `dune install` would then ship (the size guard
  stops that).

### Outputs

`out` of each derivation has the same files as before, with the same modes, and every file
is byte-identical (main.bc.js, THIRD_PARTY_NOTICES.txt, index.html, favicon.ico; the
harness's two files; `bin/helloworld.exe`). The other outputs are new: `dev` holds dune's
`lib/<package>/{META,dune-package}` and `nix-support/propagated-build-inputs`, `doc` holds
`share/doc/<package>/README.md` (dune installs the root README with every package), and
`man` is empty. `nix build` links `result-man` beside `result` (stdenv's default
`outputsToInstall`). The store names gain the `ocaml5.4.0+ox-` prefix.

## Incrementality

Each package is its own fixed derivation whose inputs are its source, its own `.files`
directory (interpolated as a separate store path, not the whole lock directory), the
helper scripts, and its dependencies' outputs. Editing one package's lock file or patch
rebuilds that package and its reverse dependencies only; the `.pkg` files are read with
`builtins.readFile`, so they are not store inputs at all, and an edit that leaves a
derivation's build script unchanged leaves its hash unchanged.

## Re-solving the lock

`nix run .#update-dune-lock` rewrites the `#rev` of each repository URL in
`dune-workspace.pkg` to what `flake.lock` has for the `oxcaml-opam` and `opam-repository`
inputs (the list and the URLs come from `opamRepos` in `flake.nix`), deletes
`dune-pkg.lock/` and runs `dune pkg lock --workspace dune-workspace.pkg dune-pkg.lock` with
the dune the lock builds. It needs the network (dune clones both repositories into
`~/.cache/dune`) and takes about 30 s. The solve is deterministic: running it on the
committed tree leaves no diff, which is what CI checks (after the build, which provides
the dune). So the sequence after `nix flake update` or a change to `depends` is: run it,
build, commit `flake.lock`, `dune-workspace.pkg` and `dune-pkg.lock/` together.

## Verified (x86_64-linux, 2026-12-20)

- All 216 locked packages and the bundle build: `nix build .#deps .#default`. The
  compiler takes about 10 minutes from source on this machine.
- `nix build .#default` runs: release build, `dune runtest test`, the dev-profile `dune
  build @check`, then `node --check` and `tests/smoke/bundle.cjs` on the installed
  bundle; `nix flake check` adds the hermetic browser suites (`e2e`). All pass.
- Against the bundle the earlier opam-nix toolchain produced (same source tree):
  `index.html` and `favicon.ico` identical; `main.bc.js` 2,133,666 bytes vs 2,133,503
  (+163). Not byte-identical, as expected: 20 packages resolve to different versions (e.g.
  gen_js_api/ojs 1.1.7+ox vs 1.1.2+ox, the `+ox1` revisions of zarith/re/angstrom/faraday;
  see dune-package-management.md). `THIRD_PARTY_NOTICES.txt` has 87 licence sections vs
  90 (a smaller closure).
- `nix run .#update-dune-lock` on the committed tree: no diff.
- With split outputs: `nix flake check` (all four browser suites pass), `nix build
  .#default .#harness .#checks.x86_64-linux.e2e`, and a bare `dune build` plus `dune
  runtest test` in `nix develop`. Editing `src/api.ml` leaves the `.#deps` derivation
  unchanged; only the app, the harness and the e2e check rebuild.
- Incrementality: adding `(run true)` to `dune-pkg.lock/stringext.1.6.0.pkg` makes `nix
  build --dry-run .#deps .#default` list 19 derivations: `stringext`, its 15
  transitive reverse dependencies in the lock (uri, uri-sexp, uri_parsing, virtual_dom,
  incr_dom, async_js, ppx_css, ppx_html, toplayer, bonsai, bonsai_concrete, bonsai_test,
  bonsai_web, bonsai_web_components, bonsai_web_test), the app, and the two aggregates
  (`deps`, the app's closure-info). The other 200 packages, the compiler
  among them, stay cached. The 16 match the reverse-dependency closure computed from
  the lock's `depends` exactly.
- With buildDunePackage (2026-12-21): `nix flake check` (exit 0; both browser engines
  print "all views passed" and "all scenarios passed"), `nix build .#default .#harness
  .#helloworld .#checks.x86_64-linux.e2e`, `nix run .#helloworld`, and a bare `dune build`
  plus `dune runtest test` in `nix develop` (OCAMLPATH holds the same 209 packages as
  before, no duplicates). Against the previous stdenv.mkDerivation build, every `out` has the
  same file list and modes, and every file is byte-identical, `main.bc.js` (2,133,666
  bytes) and `THIRD_PARTY_NOTICES.txt` included. `.#deps` has the same derivation (no lock
  package changed), `nix run .#update-dune-lock` leaves no diff, and a failing inline test
  fails `nix build .#default`.

## Limits

- No `(source (copy …))` or git sources (none in this lock; evaluation fails on them).
- No md5 checksums.
- `(substitute …)` handles the variable forms gen_ocaml_config.ml.in uses and refuses
  the rest.
- `catch_undefined_var` catches evaluation-time undefinedness only; a `.config`
  variable that turns out to be missing at build time fails the build with the variable
  named.
- The `depexts` table is only consulted for `nixos`, and names must match nixpkgs
  attributes exactly.
- `%{os_version}` is undefined (every use in this lock is inside a filter that tolerates
  that).
- The shared build helpers (`lib.sh`, `setup-hook.sh`) and the generated build-script
  preamble are inputs of every package: editing them rebuilds all 216, the compiler
  included.
- A change to a shared helper, or to the compiler's lock file, means a cold compiler
  build (about 10 minutes) before the binary cache has the new derivations; CI's first
  run after such a change pays it once.
