# Dune package management (OxCaml) — status

`dune pkg lock` resolves this project's dependencies against the OxCaml opam repository
as of dune 3.25.0 (see the history table below: it did not with 3.24.2). The solution is
committed as **`dune-pkg.lock/`**, and the workspace that produces it is
**`dune-workspace.pkg`**. Neither is at dune's default path, on purpose — see
[Layout](#layout). The committed lock is what `nix/dune-lock/` builds from (one Nix
derivation per locked package; [dune-lock-nix.md](dune-lock-nix.md)).

The day-to-day build is unchanged: an **opam switch** (`5.4.0+ox`) or the Nix flake's
opam-nix build, as the README describes. Dune's own package manager is an opt-in third
way.

## Layout

A `dune.lock/` directory next to a `dune-workspace` is picked up by every `dune build`,
which then fetches and builds the compiler and all 216 locked packages itself — inside the
Nix sandbox (no network) that fails, and in an opam switch or `nix develop` it ignores the
toolchain that is already there. Both of this project's supported builds run plain `dune
build` on a checkout, so the package-management configuration is kept where only commands
that ask for it see it:

| File                  | Role                                                                            |
| --------------------- | ------------------------------------------------------------------------------- |
| `dune-workspace.pkg`  | the workspace: `(pkg enabled)`, the two repositories pinned to flake.lock's revs, `(lock_dir (path dune-pkg.lock) …)` |
| `dune-pkg.lock/`      | the lock directory: `lock.dune` plus one `<name>.<version>.pkg` per package and a `<name>.<version>.files/` directory for the ones that carry patches |
| `dune-project`        | the `(package avalon-bonsai …)` stanza whose `depends` is what gets solved; it mirrors `query` in `flake.nix` |

Without `--workspace dune-workspace.pkg`, dune sees no workspace file and no `dune.lock/`,
so it uses the ambient toolchain exactly as before (verified: `dune build bin/index.html`
in `nix develop` completes in under a second and creates no `_build/_private`).

## Commands

```sh
# Re-solve (after bumping the repo revs in dune-workspace.pkg, or editing `depends`).
# Needs dune >= 3.25 and git; clones both repositories into ~/.cache/dune (~20 s).
dune pkg lock --workspace dune-workspace.pkg dune-pkg.lock     # add --root . in a nested worktree

# Build with dune's own package manager (fetches sources, builds the compiler: slow).
dune build --workspace dune-workspace.pkg
```

The repository revs in `dune-workspace.pkg` must be the ones `flake.lock` records for the
`oxcaml-opam` and `opam-repository` inputs (`package-defs.lock` lists them), so that the
two resolutions are over the same package universe. Keep `depends` in `dune-project` and
`query` in `flake.nix` in sync too.

## What the solver produced

216 packages, all from `(fetch (url …) (checksum …))` sources — no git sources. Versions
match the opam-nix resolution in `package-defs.json` except for 20 packages where dune's
solver picked a newer upstream release than opam did (cmdliner 2.1.2 vs 2.0.0, uri 4.4.0
vs 4.0.0, tyxml 5.0.0 vs 4.4.0, uucp 18.0.0 vs 16.0.0, ocaml-compiler-libs v0.17.0+ox1 vs
v0.12.4, gen_js_api/ojs 1.1.7+ox vs 1.1.2+ox, …) or the `+ox1` revision of a patched
package (angstrom, faraday, re, zarith). `package-defs.json` also contains 159 packages
dune did not need: opam-nix resolves with `with-test`/`with-doc` extras (ocamlformat, utop,
lsp, mdx, eio, …).

No `oxcaml-*` guard or `-patches` marker package is in the solution. The lock records
`(post true)` among the solver variable bindings: dune 3.25 evaluates `{post}` dependencies
as opam does (deferred, not driving selection), which is what the earlier failures were
about.

## History

The `oxcaml-patch-guards` package in the oxcaml repository adds, for every patchable
package `X`, a `{post}` disjunction `oxcaml-X {post} | oxcaml-X-patches {post}`, where
`oxcaml-X` conflicts with `X`. Earlier dune versions resolved the disjunction eagerly, chose
the `oxcaml-X` side and then failed on every patched package the project needs:

```
- zarith -> (problem)
    bignum v0.18~preview.133.03+642 requires >= 1.11
    oxcaml-zarith guard requires conflict with all versions
```

| Date       | dune                   | Compiler pin | oxcaml/opam-repository               | ocaml/opam-repository | Result                                   |
| ---------- | ---------------------- | ------------ | ------------------------------------ | --------------------- | ---------------------------------------- |
| 2026-06-28 | not recorded (>= 3.21) | 5.2.0+ox     | `dev` then `main`, revs not recorded | rev not recorded      | fails on the guards                      |
| 2026-12-02 | 3.24.2                 | 5.4.0+ox     | `main` @ `b55228f`                   | `aecd55c`             | fails on the guards                      |
| 2026-12-20 | 3.25.0                 | 5.4.0+ox     | `5ff118a`                            | `a41c148`             | **locks** (216 packages, 25 s), committed |

The 2026-12-20 run used the plain `depends` list (no `oxcaml-*-patches` markers, which the
earlier attempts had added in vain) and the dune 3.25.0 that the opam-nix dev shell
provides (`nix develop`).
