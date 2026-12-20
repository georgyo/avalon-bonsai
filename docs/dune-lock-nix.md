# Building from the dune lock with Nix (`nix/dune-lock/`)

A second, independent way to build this project's toolchain hermetically. The flake's
default build resolves the dependencies with opam's solver through opam-nix
(`package-defs.json`). This one takes the resolution `dune pkg lock` produced
(`dune-pkg.lock/`, see [dune-package-management.md](dune-package-management.md)) and turns
each locked package into a Nix derivation of its own, in pure Nix, without
import-from-derivation. The compiler (`oxcaml-compiler` 5.4.0-ox9) is one of those
derivations. The app is then built against them with the ambient-toolchain `dune build`
that the opam switch and the opam-nix build also use.

```sh
nix build .#dune-lock                     # the client bundle (main.bc.js, index.html, notices)
nix build .#dune-lock-deps                # every locked package, one tree of symlinks
nix build .#dune-lock-pkgs.zarith         # one package (legacyPackages)
nix build .#dune-lock-pkgs.oxcaml-compiler
nix develop .#dune-lock                   # a shell on this toolchain
```

`nix build .#default` is untouched: the two toolchains share no derivation.

## How it works

`nix/dune-lock/default.nix` is a function of the lock directory, the dune-project, the
opam repository flake inputs and a platform; `flake.nix` calls it once per system.

1. **Parse.** `sexp.nix` tokenizes a file with one `builtins.split` and folds the tokens
   into nested Nix lists; atoms and quoted strings (escapes decoded) are strings. It reads
   `lock.dune`, every `<name>.<version>.pkg`, and `dune-project`.
2. **Check the lock.** `(lang package 0.1)`; the requested platform is among
   `solved_for_platforms`; the revs in `(repositories (used …))` equal the revs of the
   `oxcaml-opam` and `opam-repository` flake inputs, in order — otherwise evaluation stops
   with the `dune pkg lock` command to re-run. (The lock and `package-defs.json` must be
   solved over the same package universe, and the opam files are read, see below.)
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
     `%{prefix}`/`%{lib}`/`%{bin}`/`%{man}`/… (`$out` and subdirectories), and any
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

The project's direct dependencies are the names in `dune-project`'s `(package (depends
…))`; `dune` plus those (and their closures, through propagation) are the build inputs of
`packages.dune-lock`, which is the `avalon-bonsai` derivation of the opam-nix build with
its inputs swapped — same build, check, install and install-check phases, so the two
bundles are directly comparable.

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
  opam-nix does the same. A lock patch whose context includes a script's first line
  would no longer apply; none in this lock does.
- **Per-package overrides** (`nix/dune-lock/overrides.nix`, two entries):
  - `oxcaml-compiler`: its Makefiles hardcode `SHELL = /usr/bin/env bash`. Same fix as
    the opam-nix overlay in `flake.nix`.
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

## Incrementality

Each package is its own fixed derivation whose inputs are its source, its own `.files`
directory (interpolated as a separate store path, not the whole lock directory), the
helper scripts, and its dependencies' outputs. Editing one package's lock file or patch
rebuilds that package and its reverse dependencies only; the `.pkg` files are read with
`builtins.readFile`, so they are not store inputs at all, and an edit that leaves a
derivation's build script unchanged leaves its hash unchanged.

## Verified (x86_64-linux, 2026-12-20)

- All 216 locked packages and the bundle build: `nix build .#dune-lock-deps .#dune-lock`.
  The compiler takes about 10 minutes from source on this machine; it is not in the
  binary cache.
- `nix build .#dune-lock` runs the same phases as `.#default`: release build, `dune
  runtest test`, the dev-profile `dune build @check`, then `node --check` and
  `tests/smoke/bundle.cjs` on the installed bundle. All pass.
- Against the opam-nix bundle: `index.html` and `favicon.ico` are identical; `main.bc.js`
  is 2,133,666 bytes vs 2,133,503 (+163). Not byte-identical, as expected: 20 packages
  resolve to different versions (e.g. gen_js_api/ojs 1.1.7+ox vs 1.1.2+ox, the `+ox1`
  revisions of zarith/re/angstrom/faraday; see dune-package-management.md).
  `THIRD_PARTY_NOTICES.txt` has 87 licence sections vs 90 (a smaller closure).
- Incrementality: adding `(run true)` to `dune-pkg.lock/stringext.1.6.0.pkg` makes `nix
  build --dry-run .#dune-lock-deps .#dune-lock` list 19 derivations: `stringext`, its 15
  transitive reverse dependencies in the lock (uri, uri-sexp, uri_parsing, virtual_dom,
  incr_dom, async_js, ppx_css, ppx_html, toplayer, bonsai, bonsai_concrete, bonsai_test,
  bonsai_web, bonsai_web_components, bonsai_web_test), the app, and the two aggregates
  (`dune-lock-deps`, the app's closure-info). The other 200 packages, the compiler
  among them, stay cached. The 16 match the reverse-dependency closure computed from
  the lock's `depends` exactly.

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
- Not wired into `checks` or CI: building the compiler from source takes long and the
  binary cache only has the opam-nix derivations. Add `dune-lock` to `checks` once the
  cache has been primed, if the second toolchain should be guarded.
