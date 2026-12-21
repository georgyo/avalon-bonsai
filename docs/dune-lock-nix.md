# Building from the dune lock with Nix (`nix/dune-lock/`)

How the flake builds this project's toolchain hermetically. It takes the resolution
`dune pkg lock` produced (`dune-pkg.lock/`, see
[dune-package-management.md](dune-package-management.md)) and turns each locked package
into a Nix derivation of its own, in pure Nix, without import-from-derivation. The
compiler (`oxcaml-compiler` 5.4.0-ox9) is one of those derivations. The project's own
packages are then built against them by `buildDuneProject` (see "Building the project"
below): `dune build -p`, `dune runtest -p` and `dune install`, with the same
ambient-toolchain dune an opam switch uses.

```sh
nix build .#default                       # the client bundle (main.bc.js, index.html, notices)
nix build .#harness .#helloworld          # the project's other two packages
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

The project's direct dependencies are the names in the `(depends …)` of `dune-project`'s
`(package …)` stanzas (their union, less the project's own packages; today they are all
declared on `avalon-bonsai`). `dune` plus those (and their closures, through propagation)
are `projectDeps`: the build inputs of every `buildDuneProject` derivation and, through
the site's, of the dev shell.

## Building the project: `buildDuneProject`

`nix/dune-lock/project.nix`, exported as `duneLock.buildDuneProject`, is this module's
counterpart of nixpkgs' `buildDunePackage` (`pkgs/build-support/ocaml/dune.nix`) for the
packages `dune-project` declares. `flake.nix` makes one call per package:

| Flake output | dune package | Installs (dune file) |
| --- | --- | --- |
| `packages.default` | `avalon-bonsai` | `main.bc.js`, `index.html`, `favicon.ico` into `share_root` (`bin/dune`) |
| `packages.harness` | `avalon-bonsai-harness` | `main.bc.js`, `index.html` into `share` (`harness/dune`) |
| `packages.helloworld` | `helloworld` | `bin/helloworld` (`public_name` in `helloworld/dune`) |

```nix
duneLock.buildDuneProject {
  pname = "avalon-bonsai";
  version = "0.1.0";
  src = self;
  # duneProjectPackages ? [ pname ]   the dune packages to build, test and install
  # duneInstallDirs ? { }             replace a `dune install` directory (below)
  # …and any stdenv.mkDerivation argument: hooks, doCheck, outputs, phases, meta
}
```

| Phase | Default |
| --- | --- |
| build | `export HOME=$TMPDIR`; `dune build -p PKGS -j $NIX_BUILD_CORES` |
| check (`doCheck`, off by default) | `dune runtest -p PKGS -j $NIX_BUILD_CORES` |
| install | `dune install --prefix $out --bindir ${!outputBin}/bin --sbindir ${!outputBin}/sbin --libdir ${!outputDev}/lib --libexecdir ${!outputDev}/lib --datadir $out/share --etcdir $out/etc --mandir ${!outputMan}/share/man --docdir ${!outputDoc}/share/doc PKGS`, then every output is created |

`DUNE_CACHE=disabled` is set for every phase. The build inputs are `projectDeps` plus any
`buildInputs` given. Each name in `duneProjectPackages` must be a package of
`dune-project` (evaluation fails otherwise), and it is read through `finalAttrs`, so
`overrideAttrs` can change it. `duneInstallDirs` (`{ datadir = "$out"; }`) replaces one or
more of the directories above; it is not a derivation attribute, so it is set in the call
rather than with `overrideAttrs`.

`-p PKGS` is `--release --only-packages PKGS`: the release profile, the default target
`@install` of those packages, and every stanza that belongs to another package hidden.
Stanzas that belong to no package (the libraries, `bin/`'s and `harness/`'s
executables, `test/`) stay visible to all of them. Inline tests are off by default in the
release profile; `test/dune` turns them on in every profile so that `dune runtest -p
avalon-bonsai` runs the unit tests. That library is not attached to a package: a private
library with `(package …)` is installed (as `<package>.__private__.<name>`), and dune
then requires its project-private dependencies (`avalon_core`) to be attached as well, which
hides them from the other packages' `-p` builds. So every package's `dune runtest -p` would
run those tests, and helloworld is checked by running the installed binary
(`installCheckPhase`) rather than with `doCheck`.

**Outputs.** `out`, `dev`, `man`, `doc`, as for the lock packages (see "Outputs" below),
for a reason besides libraries: dune installs `lib/<pkg>/META`, `lib/<pkg>/dune-package`
and `doc/<pkg>/README.md` for every package, an executable- or data-only one included.
With a single output those would land in `out`, and the site would deploy a `lib/` and a
README. Split, `out` holds exactly what the package's stanzas install (the file lists
the hand-written derivations had, except that helloworld's binary is now
`bin/helloworld`, dune's name for a `public_name`), `dev` and `doc` hold dune's
metadata, and `man` is empty. (`dune install --sections` could keep a single output by installing only
the sections listed, but it would drop silently whatever a stanza later installs anywhere
else.) As with any split derivation, `nix build` also links `result-man`.

**Layout.** The site installs into dune's `share_root` section, which is `--datadir`
itself, and its call sets `duneInstallDirs.datadir = "$out"`, so `$out` is the site as
served. The harness cannot do the same: two packages of one project that install the same
path into the same section clash (`Multiple rules generated for
_build/install/default/share/main.bc.js`) whenever both are built, as in a bare `dune
build`, so it installs into its own `share/avalon-bonsai-harness/`, and its call moves
that to the root of `$out` in `postInstall`.

What stays in `flake.nix` is what applies to one package only:

- the site: the effect-handler grep (`postBuild`), the dev-profile `dune build @check`
  (`postCheck`), the release-size guard and `THIRD_PARTY_NOTICES.txt` (`postInstall`),
  `node --check` and `tests/smoke/bundle.cjs` (`installCheckPhase`). Building
  `avalon-bonsai.install` used to be a separate check (the package was empty then and
  needed `(allow_empty)`); it is now the `-p` build itself. Building it in the dev
  profile would replace the release bundle in `_build` with the dev one.
- helloworld: its package name (`duneProjectPackages`), the installed binary's output
  (`installCheckPhase`) and `meta.mainProgram`.
- the harness: the `postInstall` move above.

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
- `nix build .#default` runs: release build, the unit tests, the dev-profile `dune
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

- `buildDuneProject` (2026-12-21), against the hand-written derivations it replaced
  (aaf8c5d): `nix flake check` (all four browser suites pass), `nix build .#default
  .#harness .#helloworld .#checks.x86_64-linux.e2e`. Every file of the site's and the
  harness's `out` is byte-identical (`main.bc.js`, `THIRD_PARTY_NOTICES.txt`,
  `index.html`, `favicon.ico`), with the same file list and modes; helloworld's binary
  is byte-identical under its new name. A failing inline test fails `nix build
  .#default` (the release-profile `dune runtest -p` runs the test bodies). `nix run
  .#helloworld`, a bare `dune build` and `dune runtest test` in `nix develop`, and `nix
  run .#update-dune-lock` (no diff) all pass.

## Limits

- No `(source (copy …))` or git sources (none in this lock; evaluation fails on them).
- No md5 checksums.
- `buildDuneProject` installs no setup hook and propagates nothing: a library a project
  package installs (into `dev`) is not put on `OCAMLPATH` for another derivation. None of
  this project's packages has one.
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
