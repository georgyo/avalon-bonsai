# Dune package management (OxCaml)

The project's main builds are the **opam switch** (`5.4.0+ox`) and the **Nix flake**
(`nix build .#default`, which is what CI uses). Dune's own package management is a
third, optional route: it resolves the dependencies against the oxcaml and upstream
opam repositories, following the official tutorial
([dune-package-management/oxcaml](https://dune.readthedocs.io/en/latest/tutorials/dune-package-management/oxcaml.html)).
It needs **dune ≥ 3.25**; the Nix dev shell pins dune 3.25.0 for this reason.

## Usage

```sh
nix develop    # or any dune >= 3.25 on PATH
dune pkg lock --workspace dune-workspace.oxcaml-pkg oxcaml-pkg.lock
dune build --workspace dune-workspace.oxcaml-pkg
```

- `dune-workspace.oxcaml-pkg` enables package management, adds the oxcaml repository
  next to upstream, and sends its lock to `oxcaml-pkg.lock/`. That directory is
  git-ignored.
- The dependencies are the `(package avalon-bonsai …)` block in `dune-project`. Keep it in
  step with the opam `query` in `flake.nix`.
- The workspace has a non-default name and the lock dir isn't the default `dune.lock` on
  purpose. With either default, every plain `dune build` (opam switch, Nix) would switch to
  dune-managed packages. Dune turns package management on automatically when a `dune.lock`
  exists in the root.

What has been verified, with dune 3.25.0: `dune pkg lock` resolves for x86_64/arm64 on
Linux and macOS (216 packages: `oxcaml-compiler` 5.4.0-ox9, the
`v0.18~preview.133.03+642` Jane Street packages, js_of_ocaml 6.4.1+ox, and `+ox`
variants of the patched upstream packages: zarith, topkg, uutf, spawn, ppxlib, …). It
was checked both at the repository revisions in `flake.lock` and at the branch heads.
Building from that lock (`dune build --workspace …`, which builds the OxCaml compiler
from source) has not been tried yet.

## Why dune 3.24 cannot lock this project

The oxcaml repository is an overlay on the upstream opam-repository. It ships
`oxcaml-patch-guards`, a `{post}` dependency of `oxcaml-compiler`. For every upstream
package `X` that OxCaml needs patched, it requires one of two packages:

- `oxcaml-X` (the guard: "X is not installed"; it conflicts with `X`), or
- `oxcaml-X-patches` ("X is installed"; it depends on the `+ox` versions of `X`).

Dune's solver handles these disjunctions fine. The problem is how dune represents
**itself**. While locking, dune enters itself into the solution as package `dune` at its
*language* version (`src/dune_pkg/dune_dep.ml`), so dune 3.24.2 appears as
`dune.3.24`. For OxCaml 5.4 the dune pair reads:

- `oxcaml-dune` (guard) conflicts with `dune {< "3.24.2"}`, and `3.24` sorts below
  `3.24.2`;
- `oxcaml-dune-patches` needs `dune` `3.20.2+ox` … `3.22.2+ox`, not `3.24`.

Neither side can be chosen, so `oxcaml-patch-guards` (and therefore the compiler) is
unsatisfiable. Dune's error report doesn't name that root cause. It lists the solver's
last attempt, in which every guard was picked: "`oxcaml-zarith` guard requires conflict
with all versions" for zarith, topkg, uutf, spawn, ppxlib, js_of_ocaml, … Depending on
the `oxcaml-X-patches` markers directly doesn't help. Relaxing only that one `oxcaml-dune`
bound in a local copy of the oxcaml repository makes dune 3.24.2 lock successfully.

dune 3.25.0 enters itself as `dune.3.25`, which satisfies the guard, so it locks
without any workaround. If a later OxCaml release raises the guard's bound past the
running dune's language version again (say to `3.25.1`), the same failure returns, and
the remedy is again a newer dune.
