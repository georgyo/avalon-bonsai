# Dune package management (OxCaml) — status

`dune pkg lock` resolves this project's dependencies against the OxCaml opam repository
as of dune 3.25.0 (it did not with 3.24.2 and earlier: see the history table below). The
solution is committed as **`dune-pkg.lock/`**, and the workspace that produces it is
**`dune-workspace.pkg`**. Neither is at dune's default path, on purpose — see
[Layout](#layout). The committed lock is what the Nix flake builds from: `nix/dune-lock/`
turns every locked package into a derivation of its own
([dune-lock-nix.md](dune-lock-nix.md)), and `nix build .#default`, `nix develop` and CI
all use that.

The day-to-day developer build is unchanged: an **opam switch** (`5.4.0+ox`) or `nix
develop`, then plain `dune build`, as the README describes. Dune's own package manager
(`dune build --workspace dune-workspace.pkg`, which fetches and builds the toolchain
itself) is an opt-in third way.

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
| `dune-project`        | the `(package …)` stanzas, whose `depends` (all on `avalon-bonsai`) are what gets solved |

Without `--workspace dune-workspace.pkg`, dune sees no workspace file and no `dune.lock/`,
so it uses the ambient toolchain exactly as before (verified: `dune build bin/index.html`
in `nix develop` completes in under a second and creates no `_build/_private`). This was
re-checked when the lock became the only toolchain source: dune 3.25 still enables package
management on the mere presence of `dune.lock/`, with or without a workspace file, so the
default name is not safe for this repository.

## Commands

```sh
# Re-solve (after `nix flake update` moved the opam repo inputs, or after editing
# `depends` in dune-project). Pins the repository revs in dune-workspace.pkg to
# flake.lock's, then runs dune pkg lock with the locked dune. Needs the network: dune
# clones both repositories into ~/.cache/dune (~30 s). CI runs it and fails on a diff.
nix run .#update-dune-lock

# The same, by hand, with any dune >= 3.25 (add --root . in a nested worktree):
dune pkg lock --workspace dune-workspace.pkg dune-pkg.lock

# Build with dune's own package manager (fetches sources, builds the compiler: slow).
dune build --workspace dune-workspace.pkg
```

The repository revs in `dune-workspace.pkg` must be the ones `flake.lock` records for the
`oxcaml-opam` and `opam-repository` inputs: `nix/dune-lock` reads the lock's
`(repositories (used …))` and refuses to evaluate if they differ, because it also reads
the opam files of those inputs for what the lock leaves out (`x-subpath`).

## What the solver produced

216 packages, all from `(fetch (url …) (checksum …))` sources — no git sources. No
`oxcaml-*` guard or `-patches` marker package is in the solution. The lock records
`(post true)` among the solver variable bindings: dune 3.25 evaluates `{post}`
dependencies as opam does (deferred, not driving selection), which is what the earlier
failures were about.

`dune` itself is not in the lock — the running dune is the build tool — so the Nix build
makes it from the release tarball the lock records for `dune-configurator` (3.25.0).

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
earlier attempts had added in vain). Until that day the flake built the toolchain through
opam-nix from a materialized opam resolution (`package-defs.json`, removed with the switch
to the lock); against it, dune's solver picked a newer upstream release for 20 packages
(cmdliner 2.1.2 vs 2.0.0, uri 4.4.0 vs 4.0.0, tyxml 5.0.0 vs 4.4.0, uucp 18.0.0 vs
16.0.0, …) and the `+ox1` revision of four patched packages (angstrom, faraday, re,
zarith), and needed 159 fewer packages (opam-nix resolved `with-test`/`with-doc` extras).
