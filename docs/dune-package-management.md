# Dune package management (OxCaml) — status

This project is built with an **opam switch** (`5.4.0+ox`) or the Nix flake, not dune's
package management. I attempted to add a dune-workspace per the official tutorial
([dune-package-management/oxcaml](https://dune.readthedocs.io/en/latest/tutorials/dune-package-management/oxcaml.html))
but `dune pkg lock` cannot resolve this project's dependencies. The attempted config
is preserved in [`dune-workspace.oxcaml-pkg.example`](../dune-workspace.oxcaml-pkg.example).

## How to build today (works)

```sh
opam switch 5.4.0+ox            # repos: oxcaml (github.com/oxcaml/opam-repository, main), default
eval $(opam env --switch=5.4.0+ox)
dune build                      # app (bin/main.bc.js)
dune runtest                    # offline unit tests (test/)
dune build --profile release bin/main.bc.js bin/index.html
```

The README's Prerequisites section has the commands that create that switch. For a hermetic
build (and what CI uses), the Nix flake wraps the same opam resolution via opam-nix:
`nix build .#default`, or `nix develop` for a shell with the toolchain (see the README's
"Building with Nix" section).

## Why `dune pkg lock` fails

The tutorial's `dune-workspace` is correct in form. The blocker is in how the
OxCaml opam-repository enforces its patched packages versus how dune's dependency
solver behaves:

- The oxcaml repo is an **overlay**, not a standalone fork — it still needs the
  upstream `opam-repository` for leaf packages (`angstrom`, `uri`, `uucp`, …).
- It ships a package **`oxcaml-patch-guards`** (pulled into any OxCaml switch) that
  adds, for every patchable package `X`, a `{post}` disjunction:
  `oxcaml-X {post} | oxcaml-X-patches {post}`.
  - `oxcaml-X` = "the patched `X` is **not** installed" (it `conflicts: [X]`).
  - `oxcaml-X-patches` = "installed" (it depends on the real `X.<ver>+ox`).
- **opam** treats `{post}` dependencies as deferred (they don't drive version
  selection), so it simply installs the real `+ox` variants (`zarith 1.14+ox`,
  `topkg 1.1.1+ox`, …) and never materializes a guard.
- **dune's solver** resolves the `{post}` disjunction eagerly and picks the
  `oxcaml-X` guard side. That guard then conflicts with the real `X` that our
  dependencies require (e.g. `bignum → zarith >= 1.11`, `fmt → topkg`), and the
  solver does not backtrack to the `-patches` side. Result:

  ```
  - zarith -> (problem)
      bignum v0.18~preview.133.03+642 requires >= 1.11
      oxcaml-zarith guard requires conflict with all versions
  ```

  The same is reported for `topkg`, `uutf`, `spawn`, `re`, `sedlex`, `ppxlib`,
  `ppxlib_ast`, `angstrom`, `base64`, `bigstringaf`, `faraday`, `gen_js_api`,
  `ocamlfind`, `ocamlbuild`, `ocaml-compiler-libs` and `js_of_ocaml` (with its
  `-compiler` and `-ppx` packages).

Explicitly depending on the `oxcaml-X-patches` markers (see the example file) does
**not** fix it — the solver still selects the guard side of the `oxcaml-patch-guards`
disjunction and then rejects the markers themselves:

```
- oxcaml-zarith-patches -> (problem)
    oxcaml-zarith guard requires conflict with all versions
    Rejected candidates:
      oxcaml-zarith-patches.enabled:
        Incompatible with restriction: conflict with all versions
```

The tutorial's hello-world locks fine because it pulls **no** patched package. This
project (bonsai_web + js_of_ocaml + ppx_*) inevitably pulls several, so it trips the
guards.

### When this was last tried

| Date       | dune                    | Compiler pin | oxcaml/opam-repository              | ocaml/opam-repository | Result                               |
| ---------- | ----------------------- | ------------ | ----------------------------------- | --------------------- | ------------------------------------ |
| 2026-06-28 | not recorded (>= 3.21)  | 5.2.0+ox     | `dev` then `main`, revs not recorded | rev not recorded      | fails on the guards                  |
| 2026-12-02 | 3.24.2                  | 5.4.0+ox     | `main` @ `b55228f`                  | `aecd55c`             | fails on the guards (output above)   |

The second run used the example file as committed, in a throwaway export of the tree, and
took about two minutes including dune's own clone of both repositories. Add a row when
you retry.

## When to retry

Re-test after an upgrade to either:
- **dune** — if its package solver gains backtracking across `{post}` disjunctions
  (or a way to prefer the `-patches` side), or
- the **oxcaml opam-repository** — if it changes the patch-guard mechanism to one
  dune's solver can resolve.

To retry:

1. Make the example's compiler pin and `depends` match `query` in `flake.nix` (they did
   on 2026-12-02), so that a failure is the solver limitation and not a stale pin.
2. Copy `dune-workspace.oxcaml-pkg.example` to `dune-workspace` and append the
   `(package …)` block from that file's trailer, uncommented, to `dune-project`. Do this
   in a scratch copy: with those two files in place every `dune build`, including the Nix
   build, switches to dune package management.
3. Run `dune pkg lock` (`--root .` in a nested worktree) and record the outcome in the
   table above.
